import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC2 (a replayed envelope is a no-op) and the processor's typing and unsupported paths.
final class EnvelopeProcessorTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice and Bob, Alice able to send to Bob (in `conversation`) and Bob to answer.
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
        return try Pair(
            alice: alice,
            bob: bob,
            conversation: alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        )
    }

    func testTheSameEnvelopeTwiceLeavesOneMessageOneGuidAndOneReceipt() async throws {
        let pair = try await pair()
        let (alice, bob, conversation) = (pair.alice, pair.bob, pair.conversation)
        try await alice.sender.sendText(conversationID: conversation, body: "once")
        let envelope = try MessagingFixture.lastEnvelope(from: alice, to: bob)

        let first = try await bob.processor.process(envelope)
        let second = try await bob.processor.process(envelope)

        guard case .storedText = first else { return XCTFail("unexpected \(first)") }
        XCTAssertEqual(second, .duplicate)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 1)
        XCTAssertEqual(
            try ProtocolFixture.rows(
                bob.database,
                "SELECT count(*) FROM processed_envelopes WHERE guid = ?",
                [envelope.guid]
            ),
            1
        )
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM processed_envelopes"), 1)
        XCTAssertEqual(
            bob.server.requests(bob.putMessages(to: alice.aci)).count,
            1,
            "the replay sent a second receipt"
        )
        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT unread_count FROM conversations WHERE recipient_aci = ?", [
                alice.aci,
            ]),
            1
        )
    }

    func testApplyingTheSameGuidTwiceRollsTheSecondTransactionBack() throws {
        let root = try XCTUnwrap(directory)
        let bob = try MessagingFixture.party("bob", in: root)
        let sender = UUID().uuidString.lowercased()
        let content = IncomingContent.text(timestamp: 7, body: "hi", quote: nil)

        let first = try bob.messages.apply(content, guid: "g-1", sourceAci: sender, sourceDeviceId: 1, receivedAt: 8)
        let second = try bob.messages.apply(content, guid: "g-1", sourceAci: sender, sourceDeviceId: 1, receivedAt: 9)

        guard case .storedText = first else { return XCTFail("unexpected \(first)") }
        XCTAssertEqual(second, .duplicate)
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 1)
        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT processed_at FROM processed_envelopes WHERE guid = 'g-1'"),
            8
        )
    }

    func testTypingStartedShowsUntilStoppedOrTheNextText() async throws {
        let pair = try await pair()
        let (alice, bob, conversation) = (pair.alice, pair.bob, pair.conversation)
        // The first message establishes the session (a typing indicator to a new peer would too).
        try await alice.sender.sendText(conversationID: conversation, body: "hi")
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)

        let typingSent = try await alice.sender.sendTyping(.started, to: bob.aci)
        XCTAssertTrue(typingSent)
        let typing = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        XCTAssertEqual(typing, .applied(.typingApplied))
        XCTAssertNotNil(try bob.messages.snapshot(conversationID: bobConversation).typingSince)

        try await alice.sender.sendTyping(.stopped, to: bob.aci)
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        XCTAssertNil(try bob.messages.snapshot(conversationID: bobConversation).typingSince)

        try await alice.sender.sendTyping(.started, to: bob.aci)
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        try await alice.sender.sendText(conversationID: conversation, body: "there")
        _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        XCTAssertNil(try bob.messages.snapshot(conversationID: bobConversation).typingSince, "a text clears typing")
    }

    func testAnUnknownKindIsStoredAsAnUnsupportedSystemRowNotDropped() async throws {
        let pair = try await pair()
        let (alice, bob) = (pair.alice, pair.bob)

        try await alice.sender.submit(
            encoded: Data(#"{"kind":"sticker","pack":"p","timestamp":42,"v":1}"#.utf8),
            timestamp: 42,
            to: bob.aci
        )
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))

        guard case let .applied(.storedUnsupported(id)) = outcome else { return XCTFail("unexpected \(outcome)") }
        XCTAssertEqual(try MessagingFixture.column(bob.database, "kind", messageID: id) as String?, "system")
        let systemType: String? = try MessagingFixture.column(bob.database, "system_type", messageID: id)
        XCTAssertEqual(systemType, "unsupported")
        XCTAssertEqual(try MessagingFixture.column(bob.database, "timestamp", messageID: id) as Int64?, 42)
    }

    func testAnUnsupportedEnvelopeTypeIsRefusedAndNotRecorded() async throws {
        let root = try XCTUnwrap(directory)
        let bob = try MessagingFixture.party("bob", in: root)
        let envelope = IncomingEnvelope(
            guid: "g-call",
            type: "call",
            sourceAci: UUID().uuidString.lowercased(),
            sourceDeviceId: 1,
            timestamp: 1,
            content: Data([1, 2, 3])
        )

        do {
            _ = try await bob.processor.process(envelope)
            XCTFail("a call envelope was processed")
        } catch {
            XCTAssertEqual(error, .unsupportedEnvelopeType)
        }
        XCTAssertFalse(try bob.messages.isProcessed(guid: "g-call"))
    }

    // MARK: - MSGR-4.7-IOS

    /// AC5: an envelope LibSignalClient refuses is recorded as an Undecryptable system row and processed (so the
    /// caller acks it); a redelivery is a duplicate and is never decrypted again.
    func testAnUndecryptableEnvelopeStoresASystemRowAndRecordsTheGuid() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let garbage = IncomingEnvelope(
            guid: "g-poison",
            type: "ciphertext",
            sourceAci: alice.aci,
            sourceDeviceId: alice.deviceId,
            timestamp: 4242,
            content: Data(repeating: 7, count: 64)
        )

        let outcome = try await bob.processor.process(garbage)

        guard case let .applied(.storedUndecryptable(id)) = outcome else { return XCTFail("unexpected \(outcome)") }
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let message = try XCTUnwrap(bob.messages.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.id, id)
        XCTAssertEqual(message.kind, .system)
        XCTAssertEqual(message.systemType, .undecryptable)
        XCTAssertEqual(message.timestamp, 4242)
        XCTAssertNil(message.body, "nothing of the ciphertext is stored")
        XCTAssertTrue(try bob.messages.isProcessed(guid: "g-poison"))
        let again = try await bob.processor.process(garbage)
        XCTAssertEqual(again, .duplicate)
        XCTAssertTrue(bob.server.requests.isEmpty, "no receipt for an undecryptable envelope")
    }

    /// Reset secure session archives every session with the conversation's peer, so the next send starts a new one
    /// from a fresh bundle.
    func testResetSecureSessionArchivesThePeersSessions() async throws {
        let pair = try await pair()
        let (alice, bob, conversation) = (pair.alice, pair.bob, pair.conversation)
        try await alice.sender.sendText(conversationID: conversation, body: "hi")
        XCTAssertEqual(try alice.party.store.activeSessionDeviceIds(for: bob.aci), [1])

        try await alice.sender.resetSecureSession(conversationID: conversation)

        XCTAssertEqual(try alice.party.store.activeSessionDeviceIds(for: bob.aci), [])
        do {
            try await alice.sender.resetSecureSession(conversationID: "missing")
            XCTFail("an unknown conversation was reset")
        } catch {
            XCTAssertEqual(error, .conversationNotFound)
        }
    }
}
