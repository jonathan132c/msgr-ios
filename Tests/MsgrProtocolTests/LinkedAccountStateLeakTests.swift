import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS AC3: what the linked iPad produces and applies stays end-to-end encrypted, encrypted at rest and out
/// of
/// the logs. One run drives the phone -> iPad apply and the iPad -> phone producer matrix; every HTTP body the iPad
/// sent,
/// the iPad's raw database and the captured process logs are then searched for the run's plaintext.
final class LinkedAccountStateLeakTests: XCTestCase {
    private var directory: URL?
    private static let body = "quasar-body-7731"
    private static let folder = "ObservatoryFolder7731"
    private static let nickname = "Marsupial7731"
    private static let phoneBody = "phone-sent-body-7731"
    private static let markers = [body, folder, nickname, phoneBody, "👍", "vector hello"]

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func contains(_ data: Data, _ needles: [String]) -> String? {
        needles.first { data.range(of: Data($0.utf8)) != nil }
    }

    /// The whole matrix: the phone's sent text applied on the iPad, then the iPad's own changes sent to the phone.
    private func drive(_ account: LinkedAccount) async throws -> [IncomingEnvelope] {
        let ipad = account.peer
        let sentSync = ContentDocument.sentSync(
            destinationAci: LinkedIPad.bobAci, timestamp: 1_800_000_000_001,
            content: .text(timestamp: 1_800_000_000_001, body: Self.phoneBody, quote: nil)
        )
        let json = try XCTUnwrap(String(bytes: sentSync.encoded(), encoding: .utf8))
        let inbound = try await LinkedIPad.phoneSends(json, in: account)
        _ = try await ipad.processor.process(inbound)

        let publisher = AccountStatePublisher(sender: ipad.sender, store: AccountStateStore(database: ipad.database))
        await publisher.publishPending()
        let before = try ipad.batches(to: account.phone.aci).count
        try await ipad.sender.sendText(conversationID: account.peerChat, body: Self.body)
        try await ipad.sender.sendReaction(
            conversationID: account.peerChat, messageID: account.peerIncoming, emoji: "👍", remove: false
        )
        let work = try ipad.conversations.createFolder(name: Self.folder)
        try ipad.conversations.assign(conversationID: account.peerChat, toFolder: work.id)
        try PeerProfileStore(database: ipad.database).setNickname(
            conversationID: account.peerChat, nickname: XCTUnwrap(ContactNickname(Self.nickname)),
            now: 1_767_225_600_000
        )
        await publisher.publishPending()
        return try ipad.batches(to: account.phone.aci).dropFirst(before).map {
            try MessagingFixture.envelope($0, from: ipad, toDevice: 1)
        }
    }

    func testNothingTheIPadSendsStoresOrLogsIsPlaintext() async throws {
        let root = try XCTUnwrap(directory)
        let account = try await LinkedIPad.account(in: root)
        let ipad = account.peer
        let capture = try ProcessLogCapture()

        let outbound = try await drive(account)
        for envelope in outbound {
            _ = try await account.phone.processor.process(envelope)
        }
        let captured = try await capture.finish()

        XCTAssertGreaterThanOrEqual(outbound.count, 4, "the producer matrix never ran")
        XCTAssertEqual(Set(outbound.map(\.type)), ["sync"])
        // Positive control: the capture works and the phone really applied the iPad's text.
        XCTAssertTrue(
            try AccountStateFixture.probe(account.phone, bob: LinkedIPad.bobAci).outgoingBodies
                .contains { $0.hasSuffix(Self.body) },
            "the phone never applied the iPad's text"
        )
        // Logs.
        let logged = Data(captured.all.utf8)
        XCTAssertNil(
            contains(logged, Self.markers + [LinkedIPad.ownAci, LinkedIPad.bobAci]),
            "content reached the logs"
        )
        // Wire: every body the iPad sent is ciphertext.
        for request in ipad.server.requests {
            let body = request.httpBody ?? Data()
            XCTAssertNil(contains(body, Self.markers), "plaintext on the relay: \(request.url?.path ?? "")")
        }
        for envelope in outbound {
            XCTAssertNil(contains(envelope.content, Self.markers))
        }
        // Disk: the iPad's raw database (and any journal) holds no plaintext and is no SQLite file.
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path)
            .map { root.appendingPathComponent($0) }.filter { $0.path.contains("linked-peer") }
            .filter { !((try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let content = try Data(contentsOf: file)
            XCTAssertNil(contains(content, Self.markers), "plaintext in \(file.lastPathComponent)")
            if file.lastPathComponent == MsgrDatabase.fileName {
                XCTAssertNil(content.range(of: Data("SQLite format 3".utf8)), "the store is a plain SQLite file")
            }
        }
        let wrongKey = InMemoryKeychain(seed: [KeychainItem.dbKey.rawValue: Data(repeating: 0x01, count: 32)])
        XCTAssertThrowsError(try MsgrDatabase.open(at: ipad.party.databaseURL, keychain: wrongKey))
    }

    func testAOneByteTamperedSyncIsNeverApplied() async throws {
        let account = try await LinkedIPad.account(in: XCTUnwrap(directory))
        let ipad = account.peer
        try await ipad.sender.sendReaction(
            conversationID: account.peerChat, messageID: account.peerIncoming, emoji: "👍", remove: false
        )
        var envelope = try MessagingFixture.envelope(
            XCTUnwrap(ipad.batches(to: account.phone.aci).last), from: ipad, toDevice: 1
        )
        var bytes = envelope.content
        bytes[bytes.count - 1] ^= 0x01
        envelope = IncomingEnvelope(
            guid: envelope.guid, type: envelope.type, sourceAci: envelope.sourceAci,
            sourceDeviceId: envelope.sourceDeviceId, timestamp: envelope.timestamp, content: bytes
        )
        let before = try AccountStateFixture.probe(account.phone, bob: LinkedIPad.bobAci)

        let outcome = try? await account.phone.processor.process(envelope)

        XCTAssertNotEqual(outcome, .applied(.accountStateApplied))
        XCTAssertNotEqual(outcome, .applied(.reactionApplied(messageID: account.phoneIncoming)))
        XCTAssertEqual(try AccountStateFixture.probe(account.phone, bob: LinkedIPad.bobAci), before)
    }
}
