import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-4.22-IOS: typing indicators travel in envelope type `typing` (the tag the relay keys its no-wake push decision
/// on), a text after them keeps `prekey` / `ciphertext`, and a received `typing` envelope applies the indicator in both
/// of its ciphertext forms — while a typing document in a plain `ciphertext` envelope from an older peer still does.
final class TypingEnvelopeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice able to send to Bob, Bob with an accepted chat with Alice (typing is never applied to a request).
    private struct Pair {
        let alice: MessagingParty
        let bob: MessagingParty
        let conversation: String
    }

    private func pair() async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        return try Pair(
            alice: alice,
            bob: bob,
            conversation: alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        )
    }

    /// `envelope` as the relay would deliver it with envelope type `type` (same ciphertext bytes).
    private func retyped(_ envelope: IncomingEnvelope, _ type: String) -> IncomingEnvelope {
        IncomingEnvelope(
            guid: envelope.guid,
            type: type,
            sourceAci: envelope.sourceAci,
            sourceDeviceId: envelope.sourceDeviceId,
            timestamp: envelope.timestamp,
            content: envelope.content
        )
    }

    /// Alice's text reaches Bob and his delivery receipt reaches Alice, so her session is no longer a pending prekey
    /// one: her next ciphertext is a SignalMessage.
    private func establishSession(_ pair: Pair) async throws {
        let (alice, bob) = (pair.alice, pair.bob)
        try await alice.sender.sendText(conversationID: pair.conversation, body: "hi")
        let text = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case .storedText(_, deliveryReceipt: .sent) = text else { return XCTFail("unexpected \(text)") }
        _ = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))
    }

    private func typingRows(_ party: MessagingParty) throws -> Int {
        try ProtocolFixture.rows(party.database, "SELECT count(*) FROM conversation_typing", [])
    }

    private func isPreKeyMessage(_ envelope: IncomingEnvelope) -> Bool {
        (try? PreKeySignalMessage(bytes: envelope.content)) != nil
    }

    // MARK: - Send

    /// AC1: every item of a typing batch carries `typing` — the first-contact (PreKeySignalMessage) batch and the
    /// established-session (SignalMessage) one alike — never `prekey` / `ciphertext`.
    func testEveryItemOfATypingBatchCarriesTheTypingEnvelopeType() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)

        let firstContact = try await alice.sender.sendTyping(.started, to: bob.aci)
        try await establishSession(pair)
        let established = try await alice.sender.sendTyping(.stopped, to: bob.aci)

        XCTAssertTrue(firstContact)
        XCTAssertTrue(established)
        let batches = try alice.batches(to: bob.aci)
        XCTAssertEqual(batches.count, 3, "typing, the session-establishing text, typing")
        let typing = try [XCTUnwrap(batches.first), XCTUnwrap(batches.last)]
        XCTAssertTrue(try isPreKeyMessage(MessagingFixture.envelope(typing[0], from: alice)))
        XCTAssertFalse(try isPreKeyMessage(MessagingFixture.envelope(typing[1], from: alice)))
        for batch in typing {
            XCTAssertFalse(batch.messages.isEmpty)
            XCTAssertEqual(
                batch.messages.map(\.type),
                Array(repeating: TypingEnvelope.type, count: batch.messages.count),
                "a typing indicator left as an ordinary message envelope"
            )
        }
        XCTAssertEqual(TypingEnvelope.type, "typing")
    }

    /// AC2: a text sent after typing still carries the per-device `prekey` / `ciphertext` type the relay alerts on.
    func testATextSentAfterTypingKeepsItsMessageEnvelopeType() async throws {
        let pair = try await pair()
        let (alice, bob, conversation) = (pair.alice, pair.bob, pair.conversation)

        try await alice.sender.sendTyping(.started, to: bob.aci)
        try await alice.sender.sendText(conversationID: conversation, body: "after typing")

        let text = try XCTUnwrap(alice.batches(to: bob.aci).last)
        XCTAssertFalse(text.messages.isEmpty)
        for message in text.messages {
            XCTAssertTrue(["prekey", "ciphertext"].contains(message.type), "a text went out as \(message.type)")
        }
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case .storedText = outcome else { return XCTFail("unexpected \(outcome)") }
    }

    // MARK: - Receive

    /// AC3: a `typing` envelope whose bytes are a PreKeySignalMessage (first contact) renders the indicator.
    func testATypingEnvelopeCarryingAPreKeySignalMessageAppliesTheIndicator() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)
        try await alice.sender.sendTyping(.started, to: bob.aci)
        let envelope = try retyped(MessagingFixture.lastEnvelope(from: alice, to: bob), TypingEnvelope.type)
        XCTAssertTrue(isPreKeyMessage(envelope), "the first-contact typing indicator is not a PreKeySignalMessage")

        let outcome = try await bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        XCTAssertEqual(try typingRows(bob), 1)
        XCTAssertTrue(try bob.messages.isProcessed(guid: envelope.guid))
    }

    /// AC3: a `typing` envelope whose bytes are a SignalMessage (established session) renders the indicator.
    func testATypingEnvelopeCarryingASignalMessageAppliesTheIndicator() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)
        try await establishSession(pair)

        try await alice.sender.sendTyping(.started, to: bob.aci)
        let envelope = try retyped(MessagingFixture.lastEnvelope(from: alice, to: bob), TypingEnvelope.type)
        XCTAssertFalse(isPreKeyMessage(envelope), "the established-session typing indicator is not a SignalMessage")

        let outcome = try await bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        XCTAssertEqual(try typingRows(bob), 1)
    }

    /// AC3 compatibility: an older peer's typing document in a plain `ciphertext` envelope still applies.
    func testATypingDocumentInACiphertextEnvelopeFromAnOlderPeerStillApplies() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)
        try await establishSession(pair)

        // What an older build submits: the typing document through the untyped submit path.
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        try await alice.sender.submit(.typing(.started, timestamp: timestamp), timestamp: timestamp, to: bob.aci)
        let envelope = try MessagingFixture.lastEnvelope(from: alice, to: bob)
        XCTAssertEqual(envelope.type, "ciphertext")

        let outcome = try await bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.typingApplied))
        XCTAssertEqual(try typingRows(bob), 1)
    }

    /// A `typing` envelope LibSignalClient refuses is only recorded (acked, never retried) and, being an ephemeral
    /// signal, never becomes an Undecryptable row; a redelivery is a duplicate.
    func testAnUndecryptableTypingEnvelopeIsRecordedWithoutAnUndecryptableRow() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let garbage = IncomingEnvelope(
            guid: "g-typing-poison",
            type: TypingEnvelope.type,
            sourceAci: alice.aci,
            sourceDeviceId: alice.deviceId,
            timestamp: 4242,
            content: Data(repeating: 7, count: 64)
        )

        let outcome = try await bob.processor.process(garbage)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try bob.messages.isProcessed(guid: "g-typing-poison"))
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages", []), 0)
        let again = try await bob.processor.process(garbage)
        XCTAssertEqual(again, .duplicate)
        XCTAssertTrue(bob.server.requests.isEmpty, "nothing is sent for an undecryptable typing envelope")
    }

    // MARK: - Only a typing document applies (MSGR-11.87-IOS)

    private func messageRows(_ party: MessagingParty) throws -> Int {
        try ProtocolFixture.rows(party.database, "SELECT count(*) FROM messages", [])
    }

    /// A text smuggled into a `typing` envelope (the relay's no-wake tag) is decrypted — the ratchet advances — but
    /// only its guid is recorded: no message row, no Unsupported row, no typing row and no delivery receipt. A later
    /// ordinary text still decrypts, so the guarded envelope kept the session in step.
    func testANonTypingDocumentInATypingEnvelopeIsOnlyRecorded() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)
        try await establishSession(pair)
        let rowsBefore = try messageRows(bob)
        let requestsBefore = bob.server.requests.count

        try await alice.sender.sendText(conversationID: pair.conversation, body: "smuggled")
        let envelope = try retyped(MessagingFixture.lastEnvelope(from: alice, to: bob), TypingEnvelope.type)
        let outcome = try await bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try messageRows(bob), rowsBefore, "a non-typing document in a typing envelope was stored")
        XCTAssertEqual(try typingRows(bob), 0)
        XCTAssertEqual(bob.server.requests.count, requestsBefore, "a delivery receipt went out for the suppressed text")
        let again = try await bob.processor.process(envelope)
        XCTAssertEqual(again, .duplicate)

        try await alice.sender.sendText(conversationID: pair.conversation, body: "after")
        let next = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case .storedText = next else { return XCTFail("the session fell out of step: \(next)") }
        XCTAssertEqual(try messageRows(bob), rowsBefore + 1)
    }

    /// The typing guard takes precedence over the call hand-off: a call step in a `typing` envelope is only recorded
    /// and never reaches the call handler.
    func testACallDocumentInATypingEnvelopeIsOnlyRecordedNotHandedOff() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)
        try await establishSession(pair)
        let handler = RecordingCallHandler()
        await bob.processor.setCallHandler(handler)
        let rowsBefore = try messageRows(bob)

        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        let hangup = try XCTUnwrap(CallContent(callId: UUID().uuidString, type: .hangup))
        try await alice.sender.submit(.call(hangup), timestamp: timestamp, to: bob.aci)
        let envelope = try retyped(MessagingFixture.lastEnvelope(from: alice, to: bob), TypingEnvelope.type)
        let outcome = try await bob.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try bob.messages.isProcessed(guid: envelope.guid))
        XCTAssertTrue(handler.signals.isEmpty, "a call step in a typing envelope was handed to the call handler")
        XCTAssertEqual(try messageRows(bob), rowsBefore)
        XCTAssertEqual(try typingRows(bob), 0)
    }
}
