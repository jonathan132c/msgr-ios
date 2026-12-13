import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-33.10-IOS AC2 through the production `EnvelopeProcessor` over two real parties: a received `screenshotPolicy`
/// moves the PEER's requirement only when newer (per chat, per direction), an equal or older one changes nothing, a
/// text with the field relearns it and a text without it never clears it; none of it is a request or a notification.
/// MSGR-33.17-IOS: a document that CHANGES the stored requirement adds exactly one system row (the second task of that
/// ticket replaces MSGR-33.10-IOS's "never a row" rule); an ignored, stale or unchanged one adds none.
final class ScreenshotPolicyReceiveTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Pair {
        let alice: MessagingParty
        let bob: MessagingParty
        /// Bob's conversation with Alice (empty when Bob has none).
        let bobConversation: String
    }

    /// One conversation row's requirement columns.
    private struct State {
        let requirement: Bool
        let stamp: Int64?
        let own: Bool
        let ownStamp: Int64?
    }

    private func pair(bobHasTheChat: Bool = true) async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let conversation = bobHasTheChat ? try bob.conversations.openOrCreateDirectConversation(aci: alice.aci) : ""
        return Pair(alice: alice, bob: bob, bobConversation: conversation)
    }

    /// Alice sends `document` to Bob and Bob's processor applies it; returns the outcome.
    @discardableResult
    private func deliver(
        _ document: ContentDocument,
        _ pair: Pair,
        guid: String = UUID().uuidString
    ) async throws -> EnvelopeOutcome {
        try await pair.alice.sender.submit(document, timestamp: pair.alice.sender.nextTimestamp(), to: pair.bob.aci)
        let batch = try XCTUnwrap(pair.alice.batches(to: pair.bob.aci).last)
        let envelope = try MessagingFixture.envelope(batch, from: pair.alice, guid: guid)
        return try await pair.bob.processor.process(envelope)
    }

    private func state(_ pair: Pair) throws -> State {
        try pair.bob.database.queue.read { db in
            let row = try XCTUnwrap(Row.fetchOne(
                db, sql: "SELECT * FROM conversations WHERE id = ?", arguments: [pair.bobConversation]
            ))
            return State(
                requirement: row["peer_screenshot_requirement"],
                stamp: row["peer_screenshot_requirement_at"],
                own: row["own_screenshot_requirement"],
                ownStamp: row["own_screenshot_requirement_at"]
            )
        }
    }

    private func count(_ pair: Pair, _ sql: String) throws -> Int {
        try pair.bob.database.queue.read { db in try Int.fetchOne(db, sql: sql) ?? 0 }
    }

    private func policy(_ on: Bool, at timestamp: Int64) -> ContentDocument {
        .screenshotPolicy(blockScreenshotters: on, timestamp: timestamp)
    }

    private func title(_ pair: Pair, _ name: String) throws {
        try pair.bob.database.queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET title = ? WHERE id = ?",
                arguments: [name, pair.bobConversation]
            )
        }
    }

    func testAPolicyRaisesThePeerRequirementAndOwesNoNotification() async throws {
        let pair = try await pair()
        try title(pair, "Mara")

        let outcome = try await deliver(policy(true, at: 100), pair, guid: "policy-1")

        XCTAssertEqual(outcome, .applied(.screenshotPolicyApplied))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome), "a policy owes a notification")
        let stored = try state(pair)
        XCTAssertTrue(stored.requirement)
        XCTAssertEqual(stored.stamp, 100)
        XCTAssertEqual(try count(pair, "SELECT COUNT(*) FROM conversations"), 1, "a policy made a conversation")
        let snapshot = try pair.bob.messages.snapshot(conversationID: pair.bobConversation)
        XCTAssertTrue(snapshot.screenshotRequirementApplies)
        XCTAssertEqual(snapshot.requestState, .accepted, "a policy changed the request state")
        // MSGR-33.17-IOS: exactly the one untyped system row, naming the chat's title and never the aci.
        let written = snapshot.messages
        XCTAssertEqual(written.map(\.body), ["Mara requires screenshot blocking"])
        XCTAssertEqual(written.first?.kind, .system)
        XCTAssertEqual(written.first?.direction, .incoming)
        XCTAssertNil(written.first?.systemType, "the row must stay untyped so nothing announces it")
    }

    func testOlderPolicyIsIgnoredAndBothGuidsAreRecorded() async throws {
        let pair = try await pair()

        try await deliver(policy(true, at: 200), pair, guid: "newer")
        let outcome = try await deliver(policy(false, at: 100), pair, guid: "older")

        XCTAssertEqual(outcome, .applied(.screenshotPolicyApplied))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome))
        let stored = try state(pair)
        XCTAssertTrue(stored.requirement, "an older policy cleared the stored requirement")
        XCTAssertEqual(stored.stamp, 200)
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: "newer"))
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: "older"))
        XCTAssertEqual(try count(pair, "SELECT COUNT(*) FROM messages"), 1, "only the newer true added a row")
        XCTAssertEqual(try count(pair, "SELECT COUNT(*) FROM conversations"), 1)
    }

    func testAnEqualTimestampNeverOverrides() async throws {
        let pair = try await pair()
        try await deliver(policy(true, at: 300), pair)

        try await deliver(policy(false, at: 300), pair)

        XCTAssertTrue(try state(pair).requirement)
    }

    func testANewerPolicyClearsIt() async throws {
        let pair = try await pair()
        try await deliver(policy(true, at: 100), pair)

        try await deliver(policy(false, at: 200), pair)

        let stored = try state(pair)
        XCTAssertFalse(stored.requirement)
        XCTAssertEqual(stored.stamp, 200)
        let snapshot = try pair.bob.messages.snapshot(conversationID: pair.bobConversation)
        XCTAssertFalse(snapshot.screenshotRequirementApplies)
    }

    /// Per-direction rule: the peer's policy never touches this account's own requirement of the peer.
    func testAPeerPolicyNeverTouchesTheOwnDirection() async throws {
        let pair = try await pair()
        let stamped = try pair.bob.messages.setOwnScreenshotRequirement(
            conversationID: pair.bobConversation, on: true, timestamp: 50
        )

        try await deliver(policy(false, at: 9000), pair)

        let stored = try state(pair)
        XCTAssertTrue(stored.own, "the peer's policy cleared this account's own requirement")
        XCTAssertEqual(stored.ownStamp, stamped)
        XCTAssertFalse(stored.requirement)
    }

    /// A policy from an aci with no conversation here records only its guid: no row, no conversation, no request.
    func testAPolicyFromAnUnknownAciRecordsOnlyTheGuid() async throws {
        let pair = try await pair(bobHasTheChat: false)

        let outcome = try await deliver(policy(true, at: 100), pair, guid: "stranger")

        XCTAssertEqual(outcome, .applied(.screenshotPolicyApplied))
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: "stranger"))
        XCTAssertEqual(try count(pair, "SELECT COUNT(*) FROM conversations"), 0, "a stranger's policy made a request")
        XCTAssertEqual(try count(pair, "SELECT COUNT(*) FROM messages"), 0)
    }

    func testABlockedSenderRecordsOnlyTheGuid() async throws {
        let pair = try await pair()
        try pair.bob.conversations.setBlocked(true, conversationID: pair.bobConversation)

        let outcome = try await deliver(policy(true, at: 100), pair, guid: "blocked")

        XCTAssertEqual(outcome, .droppedFromBlocked)
        XCTAssertTrue(try pair.bob.messages.isProcessed(guid: "blocked"))
        XCTAssertFalse(try state(pair).requirement, "a blocked sender's policy was applied")
    }

    /// AC2, second half: a text WITHOUT the field leaves a stored true as true — and is stored as a message.
    func testATextWithoutTheFieldNeverClears() async throws {
        let pair = try await pair()
        try await deliver(policy(true, at: 100), pair)

        let outcome = try await deliver(.text(timestamp: 300, body: "hello", quote: nil), pair)

        guard case .storedText = outcome else { return XCTFail("\(outcome)") }
        let stored = try state(pair)
        XCTAssertTrue(stored.requirement, "a text without the field cleared the requirement")
        XCTAssertEqual(stored.stamp, 100)
        XCTAssertEqual(try count(pair, "SELECT COUNT(*) FROM messages"), 2, "the policy row and the text")
    }

    /// A peer that lost its state relearns it from the next text: the requirement at the TEXT's timestamp.
    func testATextWithTheFieldRelearnsIt() async throws {
        let pair = try await pair()
        let text = ContentDocument.text(timestamp: 700, body: "hello", quote: nil, blockScreenshotters: true)

        let outcome = try await deliver(text, pair)

        guard case .storedText = outcome else { return XCTFail("\(outcome)") }
        let stored = try state(pair)
        XCTAssertTrue(stored.requirement)
        XCTAssertEqual(stored.stamp, 700)
    }

    /// An OLDER text with the field never overrides a newer policy that withdrew the requirement.
    func testAnOlderTextWithTheFieldDoesNotOverrideANewerWithdrawal() async throws {
        let pair = try await pair()
        try await deliver(policy(false, at: 900), pair)

        try await deliver(.text(timestamp: 800, body: "late", quote: nil, blockScreenshotters: true), pair)

        XCTAssertFalse(try state(pair).requirement)
    }

    /// A phone and its linked device 2 (same aci and identity), both with a chat with Bob.
    private struct LinkedAccount {
        let phone: MessagingParty
        let device2: MessagingParty
        let phoneConversation: String
        let device2Conversation: String
    }

    private func linkedAccount() async throws -> LinkedAccount {
        let root = try XCTUnwrap(directory)
        let phone = try MessagingFixture.party("phone", in: root)
        let device2 = try MessagingFixture.party(
            "device-2", in: root, aci: phone.aci, deviceId: 2, identity: phone.party.identity
        )
        let bob = try MessagingFixture.party("bob", in: root)
        let upload2 = try await MessagingFixture.publish(device2)
        try phone.server.on(
            "GET /v1/keys/\(phone.aci)/2",
            MessagingFixture.bundle(upload2, [
                MessagingFixture.device(upload2, deviceId: 2, registrationId: device2.registrationId),
            ])
        )
        let devices = [1, 2].map { #"{"deviceId":\#($0),"name":null,"created":1,"lastSeen":2}"# }
        phone.server.on("GET /v1/devices", .json(200, #"{"devices":[\#(devices.joined(separator: ","))]}"#))
        phone.server.on(phone.putMessages(to: phone.aci), ProtocolFixture.accepted)
        try await MessagingFixture.connect(phone, to: bob, upload: MessagingFixture.publish(bob))
        return try LinkedAccount(
            phone: phone,
            device2: device2,
            phoneConversation: phone.conversations.openOrCreateDirectConversation(aci: bob.aci),
            device2Conversation: device2.conversations.openOrCreateDirectConversation(aci: bob.aci)
        )
    }

    /// Another own device's `sentSync` of a policy moves this account's OWN requirement of that chat only.
    func testAnOwnDevicesSyncMovesTheOwnDirectionOnly() async throws {
        let account = try await linkedAccount()
        let (phone, device2) = (account.phone, account.device2)
        let (phoneConversation, device2Conversation) = (account.phoneConversation, account.device2Conversation)
        try await device2.database.queue.write { db in
            try db.execute(
                sql: """
                UPDATE conversations SET peer_screenshot_requirement = 1, peer_screenshot_requirement_at = 5
                WHERE id = ?
                """,
                arguments: [device2Conversation]
            )
        }

        try await phone.sender.sendScreenshotPolicy(conversationID: phoneConversation, on: true)
        let sync = try XCTUnwrap(phone.batches(to: phone.aci).first)
        let outcome = try await device2.processor.process(
            MessagingFixture.envelope(sync, from: phone, toDevice: 2, guid: "sync-1")
        )

        XCTAssertEqual(outcome, .applied(.screenshotPolicyApplied))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(outcome))
        let (own, peer, peerStamp) = try await device2.database.queue.read { db in
            let row = try XCTUnwrap(Row.fetchOne(
                db, sql: "SELECT * FROM conversations WHERE id = ?", arguments: [device2Conversation]
            ))
            return (
                row["own_screenshot_requirement"] as Bool?,
                row["peer_screenshot_requirement"] as Bool?,
                row["peer_screenshot_requirement_at"] as Int64?
            )
        }
        XCTAssertEqual(own, true)
        XCTAssertEqual(peer, true, "the own sync touched the peer's direction")
        XCTAssertEqual(peerStamp, 5)
        // MSGR-33.17-IOS: the own sync adds exactly one outgoing "You required …" row, never the <Name> form.
        let written = try device2.messages.snapshot(conversationID: device2Conversation).messages
        XCTAssertEqual(written.map(\.body), ["You required screenshot blocking"])
        XCTAssertEqual(written.first?.kind, .system)
        XCTAssertEqual(written.first?.direction, .outgoing)
        XCTAssertEqual(written.first?.status, .sent)
        XCTAssertNil(written.first?.systemType)

        try await phone.sender.sendScreenshotPolicy(conversationID: phoneConversation, on: false)
        let off = try XCTUnwrap(phone.batches(to: phone.aci).last)
        _ = try await device2.processor.process(
            MessagingFixture.envelope(off, from: phone, toDevice: 2, guid: "sync-2")
        )
        let bodies = try device2.messages.snapshot(conversationID: device2Conversation).messages.map(\.body)
        XCTAssertEqual(bodies, ["You required screenshot blocking", "You stopped requiring screenshot blocking"])
    }
}
