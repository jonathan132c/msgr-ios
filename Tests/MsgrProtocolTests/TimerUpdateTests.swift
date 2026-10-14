import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.3-IOS over two real parties (LibSignalClient sessions, encrypted stores, stub servers, one injected clock):
/// picking a timer submits the canonical `timerUpdate` document and inserts the exact system row on both sides, and a
/// timed text counts down from send on the sender and from the read on the receiver.
final class TimerUpdateTests: XCTestCase {
    private var directory: URL?
    /// A whole second, so ms-epoch arithmetic in the assertions is exact.
    private let clock = TestClock(Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))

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
        /// Alice's conversation with Bob.
        let conversation: String
    }

    private func pair() async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root, clock: clock.clock)
        let bob = try MessagingFixture.party("bob", in: root, clock: clock.clock)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        return Pair(alice: alice, bob: bob, conversation: conversation)
    }

    /// Bob's plaintext of Alice's last submission (decrypted by hand, so the exact bytes can be compared).
    private func plaintext(of pair: Pair) throws -> String {
        let envelope = try MessagingFixture.lastEnvelope(from: pair.alice, to: pair.bob)
        XCTAssertEqual(envelope.type, "prekey")
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: pair.alice.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: pair.bob.aci, deviceId: 1),
            sessionStore: pair.bob.party.store,
            identityStore: pair.bob.party.store,
            preKeyStore: pair.bob.party.store,
            signedPreKeyStore: pair.bob.party.store,
            kyberPreKeyStore: pair.bob.party.store,
            context: NullContext()
        )
        XCTAssertEqual(padded.count % 160, 0, "padded to a 160-byte multiple")
        return try XCTUnwrap(String(bytes: ContentPadding.unpad(padded), encoding: .utf8))
    }

    /// AC1: 1 week picked → the submitted content, the conversation's timer and the exact system row.
    func testPickingOneWeekSubmitsTheTimerUpdateAndStoresTheTimerAndSystemRow() async throws {
        let pair = try await pair()

        let rowID = try await pair.alice.sender.sendTimerUpdate(conversationID: pair.conversation, seconds: 604_800)

        let batch = try XCTUnwrap(pair.alice.batches(to: pair.bob.aci).last)
        XCTAssertEqual(
            try plaintext(of: pair),
            #"{"expireTimerSeconds":604800,"kind":"timerUpdate","timestamp":\#(batch.timestamp),"v":1}"#
        )
        XCTAssertEqual(batch.timestamp, clock.milliseconds)
        let snapshot = try pair.alice.messages.snapshot(conversationID: pair.conversation)
        XCTAssertEqual(snapshot.timerSeconds, 604_800)
        let row = try XCTUnwrap(snapshot.messages.first { $0.id == rowID })
        XCTAssertEqual(row.kind, .system)
        XCTAssertNil(row.systemType)
        XCTAssertEqual(row.body, "You set disappearing messages to 1 week")
    }

    func testTurningTheTimerOffSendsZeroAndSaysSo() async throws {
        let pair = try await pair()
        try await pair.alice.sender.sendTimerUpdate(conversationID: pair.conversation, seconds: 30)

        let rowID = try await pair.alice.sender.sendTimerUpdate(conversationID: pair.conversation, seconds: 0)

        XCTAssertNil(try pair.alice.messages.snapshot(conversationID: pair.conversation).timerSeconds)
        XCTAssertEqual(
            try MessagingFixture.column(pair.alice.database, "body", messageID: rowID) as String?,
            "You turned off disappearing messages"
        )
    }

    /// The receiving side applies the same timer and names the sender by the conversation's title; no delivery receipt
    /// goes back for a timer change (only texts are acknowledged).
    func testAnIncomingTimerUpdateAppliesTheTimerAndNamesTheSender() async throws {
        let pair = try await pair()
        let bobConversation = try pair.bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        try await pair.bob.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = 'Alice' WHERE id = ?", arguments: [bobConversation])
        }
        try await pair.alice.sender.sendTimerUpdate(conversationID: pair.conversation, seconds: 30)

        let envelope = try MessagingFixture.lastEnvelope(from: pair.alice, to: pair.bob)
        let outcome = try await pair.bob.processor.process(envelope)

        guard case let .applied(.timerApplied(rowID, conversation)) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(conversation, bobConversation)
        XCTAssertEqual(try pair.bob.messages.timerSeconds(conversationID: bobConversation), 30)
        XCTAssertEqual(
            try MessagingFixture.column(pair.bob.database, "body", messageID: rowID) as String?,
            "Alice set disappearing messages to 30 seconds"
        )
        XCTAssertTrue(pair.bob.server.requests(pair.bob.putMessages(to: pair.alice.aci)).isEmpty)
    }

    /// AC2 end to end: the sender's copy expires 30 s after send; the receiver's copy carries the sender's timer, has
    /// no expiry until read, then expires 30 s after the read (read 100 s later → T + 130 s).
    func testATimedTextCountsDownFromSendAndFromRead() async throws {
        let pair = try await pair()
        try pair.alice.messages.setLocalTimer(conversationID: pair.conversation, seconds: 30, timestamp: 1)
        let sentAt = clock.milliseconds

        let sentID = try await pair.alice.sender.sendText(conversationID: pair.conversation, body: "gone soon")

        XCTAssertEqual(
            try MessagingFixture.column(pair.alice.database, "expires_at", messageID: sentID) as Int64?,
            sentAt + 30000
        )
        XCTAssertTrue(try plaintextMentionsTimer(of: pair), "the text carries the sender's timer")
    }

    func testTheReceiversCountdownStartsAtTheRead() async throws {
        let pair = try await pair()
        try pair.alice.messages.setLocalTimer(conversationID: pair.conversation, seconds: 30, timestamp: 1)
        try await pair.alice.sender.sendText(conversationID: pair.conversation, body: "gone soon")
        let deliveredAt = clock.milliseconds

        guard case let .storedText(bobID, _) = try await pair.bob.processor.process(
            MessagingFixture.lastEnvelope(from: pair.alice, to: pair.bob)
        ) else { return XCTFail("not stored") }
        XCTAssertNil(
            try MessagingFixture.column(pair.bob.database, "expires_at", messageID: bobID) as Int64?,
            "NULL until read"
        )
        XCTAssertEqual(
            try MessagingFixture.column(pair.bob.database, "expire_timer_seconds", messageID: bobID) as Int?,
            30
        )

        clock.advance(seconds: 100)
        let bobConversation = try pair.bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        // Alice is new to Bob, so her text opened a message request (MSGR-5.7-IOS), which a view never marks read.
        try pair.bob.conversations.acceptRequest(conversationID: bobConversation)
        try await ReadReceiptCoordinator(messages: pair.bob.messages, sender: pair.bob.sender)
            .conversationViewed(conversationID: bobConversation)

        XCTAssertEqual(
            try MessagingFixture.column(pair.bob.database, "expires_at", messageID: bobID) as Int64?,
            deliveredAt + 130_000
        )
    }

    private func plaintextMentionsTimer(of pair: Pair) throws -> Bool {
        try plaintext(of: pair).contains(#""expireTimerSeconds":30,"#)
    }
}
