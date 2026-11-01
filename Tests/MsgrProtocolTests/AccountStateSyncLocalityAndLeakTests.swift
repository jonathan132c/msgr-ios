import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.5-IOS AC2: what is local stays local — per-device settings, a message EXPIRING and Report's local-only
/// conversation wipe emit nothing account-wide (an explicit timer stop emits exactly one change, Report exactly its
/// server-held block) — and nothing an account-state round sends to the relay or writes to the process's stdout,
/// stderr or unified log carries plaintext, a key or a device credential.
final class AccountStateSyncLocalityAndLeakTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// What the peer's production processor made of each of `envelopes`.
    private static func apply(
        _ envelopes: [IncomingEnvelope],
        on peer: MessagingParty
    ) async throws -> [EnvelopeOutcome] {
        var outcomes: [EnvelopeOutcome] = []
        for envelope in envelopes {
            try await outcomes.append(peer.processor.process(envelope))
        }
        return outcomes
    }

    func testLocalOnlyChangesEmitNothingAndAnExplicitStopEmitsExactlyOneChange() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        let preferences = PreferencesStore(database: phone.database)

        // Per-device appearance / security settings: App lock, Block screenshots, Always relay calls.
        let perDevice = try await AccountStateFixture.phoneEmits(account) {
            var local = try preferences.read()
            local.appLock = true
            local.blockScreenshots = false
            local.alwaysRelayCalls = true
            try preferences.write(local)
            await publisher.publishPending()
        }
        XCTAssertEqual(perDevice, [], "a per-device setting was promoted into an account-wide change")

        // An explicit timer change emits exactly one change …
        let set = try await AccountStateFixture.phoneEmits(account) {
            try await phone.sender.sendTimerUpdate(conversationID: account.phoneChat, seconds: 60)
            try await phone.sender.sendText(conversationID: account.phoneChat, body: "this one disappears")
        }
        XCTAssertEqual(set.count, 2, "the timer change and the text's own copy")
        _ = try await Self.apply(set, on: account.peer)
        XCTAssertEqual(try AccountStateFixture.probe(account.peer, bob: account.bob.aci).timer, 60)
        // … a message EXPIRING emits nothing (each device runs its own countdown) …
        let expiry = try await AccountStateFixture.phoneEmits(account) {
            let swept = try phone.messages.deleteExpired(now: Date().addingTimeInterval(3600))
            XCTAssertFalse(swept.isEmpty, "nothing expired: the expiry clause pins nothing")
            await publisher.publishPending()
        }
        XCTAssertEqual(expiry, [], "a local expiry was promoted into an account-wide deletion")
        // … and an explicit STOP emits exactly one change, which stops the peer's timer.
        let stop = try await AccountStateFixture.phoneEmits(account) {
            try await phone.sender.sendTimerUpdate(conversationID: account.phoneChat, seconds: 0)
        }
        XCTAssertEqual(stop.count, 1)
        let stopped = try await Self.apply(stop, on: account.peer)
        XCTAssertEqual(stopped, [.applied(.accountStateApplied)])
        XCTAssertNil(try AccountStateFixture.probe(account.peer, bob: account.bob.aci).timer)

        // Report: the server-held block is account-wide; the local wipe of the conversation is not.
        let peerMessages = try MessagingFixture.messageCount(account.peer)
        XCTAssertGreaterThan(peerMessages, 0)
        let requests = ConversationRequestActions(
            client: phone.server.client, messages: phone.messages, conversations: phone.conversations,
            sender: phone.sender
        )
        let report = try await AccountStateFixture.phoneEmits(account) {
            try await requests.report(conversationID: account.phoneChat)
            await publisher.publishPending()
        }
        XCTAssertEqual(report.count, 1, "Report sent more than its block")
        let reported = try await Self.apply(report, on: account.peer)
        XCTAssertEqual(reported, [.applied(.accountStateApplied)])
        XCTAssertEqual(try MessagingFixture.messageCount(phone), 0, "the phone's local wipe did not happen")
        XCTAssertEqual(try MessagingFixture.messageCount(account.peer), peerMessages, "the local wipe was synced")
        XCTAssertTrue(try AccountStateFixture.probe(account.peer, bob: account.bob.aci).blocked)
    }

    // swiftlint:disable:next function_body_length
    func testRelayBodiesCarryOnlyCiphertextAndNothingReachesTheLogs() async throws {
        let account = try await AccountStateFixture.account(in: XCTUnwrap(directory))
        let phone = account.phone
        let publisher = AccountStatePublisher(sender: phone.sender, store: AccountStateStore(database: phone.database))
        await publisher.publishPending()
        let secretBody = "a body the relay must never read qz7"
        let secretFolder = "Secret Folder qz7"
        let identity = phone.party.identity
        let capture = try ProcessLogCapture()

        let envelopes = try await AccountStateFixture.phoneEmits(account) {
            try await phone.sender.sendText(conversationID: account.phoneChat, body: secretBody)
            try await phone.sender.sendReaction(
                conversationID: account.phoneChat, messageID: account.phoneIncoming, emoji: "👍", remove: false
            )
            let folder = try phone.conversations.createFolder(name: secretFolder)
            try phone.conversations.assign(conversationID: account.phoneChat, toFolder: folder.id)
            var changed = try PreferencesStore(database: phone.database).read()
            changed.typingIndicators = false
            try PreferencesStore(database: phone.database).write(changed)
            await publisher.publishPending()
            try phone.messages.deleteForMe(messageID: AccountStateFixture.messageID(phone, body: secretBody))
            await publisher.publishPending()
        }
        for envelope in envelopes {
            _ = try await account.peer.processor.process(envelope)
        }
        let captured = try await capture.finish()

        XCTAssertGreaterThanOrEqual(envelopes.count, 5, "the round sent too little to prove anything")
        let secrets: [(String, Data)] = [
            ("body", Data(secretBody.utf8)),
            ("folder name", Data(secretFolder.utf8)),
            ("bob's aci", Data(account.bob.aci.utf8)),
            ("identity private key", identity.privateKey.serialize()),
            ("device credential", Data("pw-phone".utf8)),
        ]
        for request in phone.server.requests(phone.putMessages(to: phone.aci)) {
            let body = try XCTUnwrap(request.httpBody)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["messages", "timestamp"], "the relay body carries more than routing")
            for entry in try XCTUnwrap(object["messages"] as? [[String: Any]]) {
                XCTAssertEqual(
                    Set(entry.keys), ["content", "destinationDeviceId", "destinationRegistrationId", "type"]
                )
                XCTAssertEqual(entry["type"] as? String, "sync")
            }
            for (name, bytes) in secrets {
                XCTAssertNil(body.range(of: bytes), "the relay body carries the \(name)")
                XCTAssertNil(
                    body.range(of: Data(bytes.base64EncodedString().utf8)),
                    "the relay body carries the \(name), base64"
                )
            }
        }
        for (name, bytes) in secrets {
            let text = String(bytes: bytes, encoding: .utf8) ?? bytes.base64EncodedString()
            XCTAssertFalse(captured.all.contains(bytes.base64EncodedString()), "the logs carry the \(name)")
            if name != "identity private key" {
                XCTAssertFalse(captured.all.contains(text), "the logs carry the \(name)")
            }
        }
        let peerFolders = try AccountStateFixture.probe(account.peer, bob: account.bob.aci).folders
        XCTAssertTrue(peerFolders.first?.contains(secretFolder) == true, "the round never reached the peer")
    }
}

extension MessagingFixture {
    /// How many message rows `party` holds.
    static func messageCount(_ party: MessagingParty) throws -> Int {
        try party.database.queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM messages") ?? 0 }
    }
}
