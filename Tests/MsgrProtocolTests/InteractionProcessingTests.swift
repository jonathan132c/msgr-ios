import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.7-IOS AC1 / AC2: reactions and edits end to end — encrypted by one party's `MessageSender`, decrypted and
/// applied by the other's `EnvelopeProcessor` — plus pins over the same path.
final class InteractionProcessingTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A (Alice) and B (Bob), each with an accepted chat with the other; Alice has sent "hi" and Bob stored it.
    private struct Chat {
        let alice: MessagingParty
        let bob: MessagingParty
        let aliceConversation: String
        let bobConversation: String
        /// Alice's outgoing "hi" (her row) and Bob's incoming copy of it.
        let aliceMessage: String
        let bobMessage: String
        let bobUpload: PreKeyUpload
    }

    private func chat() async throws -> Chat {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let bobUpload = try await MessagingFixture.publish(bob)
        try MessagingFixture.connect(alice, to: bob, upload: bobUpload)
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let aliceConversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let aliceMessage = try await alice.sender.sendText(conversationID: aliceConversation, body: "hi")
        let stored = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedText(bobMessage, _) = stored else {
            // Fail loudly: a skip here would let a processing regression pass the gate unseen.
            XCTFail("unexpected \(stored)")
            throw UnexpectedOutcome(description: "unexpected \(stored)")
        }
        // Bob's receipt established his session to Alice; Alice processes it so her ratchet follows.
        _ = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))
        return Chat(
            alice: alice,
            bob: bob,
            aliceConversation: aliceConversation,
            bobConversation: bobConversation,
            aliceMessage: aliceMessage,
            bobMessage: bobMessage,
            bobUpload: bobUpload
        )
    }

    private func reactions(_ database: MsgrDatabase, messageID: String) throws -> [Row] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM reactions WHERE message_id = ?", arguments: [messageID])
        }
    }

    // MARK: - AC1

    func testAChangedReactionReplacesTheSendersRowAndRemoveClearsIt() async throws {
        let chat = try await chat()
        let (alice, bob) = (chat.alice, chat.bob)

        try await bob.sender.sendReaction(
            conversationID: chat.bobConversation,
            messageID: chat.bobMessage,
            emoji: "👍",
            remove: false
        )
        let thumbs = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))
        // MSGR-19.5-IOS: Bob reacted to Alice's OWN message, so Alice is owed a notification naming it.
        guard case let .applied(.reactionApplied(reacted, notice?)) = thumbs else {
            return XCTFail("unexpected \(thumbs)")
        }
        XCTAssertEqual(reacted, chat.aliceMessage)
        XCTAssertEqual(notice.messageID, chat.aliceMessage)
        XCTAssertEqual(notice.reactorAci, bob.aci)

        try await bob.sender.sendReaction(
            conversationID: chat.bobConversation,
            messageID: chat.bobMessage,
            emoji: "❤️",
            remove: false
        )
        _ = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))

        let rows = try reactions(alice.database, messageID: chat.aliceMessage)
        XCTAssertEqual(rows.count, 1, "one reaction per sender per message")
        XCTAssertEqual(rows.first?["sender_aci"] as String?, bob.aci)
        XCTAssertEqual(rows.first?["emoji"] as String?, "❤️")
        let message = try XCTUnwrap(
            alice.messages.snapshot(conversationID: chat.aliceConversation).messages
                .first { $0.id == chat.aliceMessage }
        )
        XCTAssertEqual(message.reactions, [MessageReaction(emoji: "❤️", count: 1, includesMine: false)])

        try await bob.sender.sendReaction(
            conversationID: chat.bobConversation,
            messageID: chat.bobMessage,
            emoji: "❤️",
            remove: true
        )
        _ = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))

        XCTAssertTrue(try reactions(alice.database, messageID: chat.aliceMessage).isEmpty, "remove cleared it")
        XCTAssertTrue(try reactions(bob.database, messageID: chat.bobMessage).isEmpty, "and on the reactor's side")
    }

    func testAReactionNamingNoMessageHereIsRecordedAndIgnored() async throws {
        let chat = try await chat()
        let (alice, bob) = (chat.alice, chat.bob)
        let document = ContentDocument.reaction(
            timestamp: 9,
            target: ContentDocument.Target(timestamp: 1, authorAci: alice.aci),
            emoji: "👍",
            remove: false
        )

        try await bob.sender.submit(encoded: document.encoded(), timestamp: 9, to: alice.aci)
        let envelope = try MessagingFixture.lastEnvelope(from: bob, to: alice)
        let outcome = try await alice.processor.process(envelope)

        XCTAssertEqual(outcome, .applied(.ignored))
        XCTAssertTrue(try alice.messages.isProcessed(guid: envelope.guid))
        XCTAssertEqual(try ProtocolFixture.rows(alice.database, "SELECT count(*) FROM reactions"), 0)
    }

    // MARK: - AC2

    /// Alice edits her "hi" at `offset` after it; Bob processes the edit.
    private func edit(_ chat: Chat, by party: MessagingParty, after offset: Int64) async throws -> EnvelopeOutcome {
        let original = try XCTUnwrap(
            MessagingFixture.column(chat.alice.database, "timestamp", messageID: chat.aliceMessage) as Int64?
        )
        let editTimestamp = original + offset
        let document = ContentDocument.edit(timestamp: editTimestamp, targetTimestamp: original, body: "hello")
        try await party.sender.submit(encoded: document.encoded(), timestamp: editTimestamp, to: chat.bob.aci)
        return try await chat.bob.processor.process(MessagingFixture.lastEnvelope(from: party, to: chat.bob))
    }

    private static let hours23: Int64 = 23 * 60 * 60 * 1000
    private static let hours25: Int64 = 25 * 60 * 60 * 1000

    func testAnEditFromTheOriginalSenderWithin24HoursReplacesTheBodyAndKeepsTheOld() async throws {
        let chat = try await chat()

        let outcome = try await edit(chat, by: chat.alice, after: Self.hours23)

        XCTAssertEqual(outcome, .applied(.editApplied(messageID: chat.bobMessage)))
        let bob = chat.bob
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "body", messageID: chat.bobMessage) as String?,
            "hello"
        )
        XCTAssertEqual(try bob.messages.editHistory(messageID: chat.bobMessage), ["hi"])
        let message = try XCTUnwrap(
            bob.messages.snapshot(conversationID: chat.bobConversation).messages.first { $0.id == chat.bobMessage }
        )
        XCTAssertNotNil(message.editedAt, "the bubble's status reads Edited")
        XCTAssertEqual(
            try ProtocolFixture.rows(
                bob.database,
                "SELECT count(*) FROM messages WHERE system_type = 'droppedContent'"
            ),
            0
        )
    }

    func testAnEditAfter24HoursIsDroppedAndRecorded() async throws {
        let chat = try await chat()

        let outcome = try await edit(chat, by: chat.alice, after: Self.hours25)

        guard case let .applied(.storedDroppedContent(dropped)) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        let bob = chat.bob
        XCTAssertEqual(try MessagingFixture.column(bob.database, "body", messageID: chat.bobMessage) as String?, "hi")
        XCTAssertEqual(try bob.messages.editHistory(messageID: chat.bobMessage), [])
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "system_type", messageID: dropped) as String?,
            "droppedContent"
        )
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "conversation_id", messageID: dropped) as String?,
            chat.bobConversation
        )
    }

    func testAnEditFromAnotherAciIsDroppedAndTheOriginalIsUntouched() async throws {
        let chat = try await chat()
        let root = try XCTUnwrap(directory)
        let carol = try MessagingFixture.party("carol", in: root)
        // Carol gets Bob's second one-time prekey (Alice's session consumed the first).
        try carol.server.on(
            "GET /v1/keys/\(chat.bob.aci)/*",
            MessagingFixture.bundle(chat.bobUpload, [
                MessagingFixture.device(
                    chat.bobUpload,
                    deviceId: chat.bob.deviceId,
                    registrationId: chat.bob.registrationId,
                    oneTime: 1
                ),
            ])
        )
        carol.server.on(carol.putMessages(to: chat.bob.aci), ProtocolFixture.accepted)
        let carolConversation = try chat.bob.conversations.openOrCreateDirectConversation(aci: carol.aci)

        let outcome = try await edit(chat, by: carol, after: Self.hours23)

        guard case let .applied(.storedDroppedContent(dropped)) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        let bob = chat.bob
        XCTAssertEqual(try MessagingFixture.column(bob.database, "body", messageID: chat.bobMessage) as String?, "hi")
        XCTAssertEqual(try bob.messages.editHistory(messageID: chat.bobMessage), [])
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "conversation_id", messageID: dropped) as String?,
            carolConversation,
            "the dropped row is recorded where the edit came from"
        )
    }

    // MARK: - Pins

    func testAPinFromThePeerPinsTheNamedMessageAndUnpinReleasesIt() async throws {
        let chat = try await chat()
        let (alice, bob) = (chat.alice, chat.bob)

        try await bob.sender.sendPin(conversationID: chat.bobConversation, messageID: chat.bobMessage, unpin: false)
        let pinned = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))

        XCTAssertEqual(pinned, .applied(.pinApplied(messageID: chat.aliceMessage)))
        XCTAssertEqual(try alice.messages.snapshot(conversationID: chat.aliceConversation).pinnedMessageIDs, [
            chat.aliceMessage,
        ])
        XCTAssertEqual(try bob.messages.snapshot(conversationID: chat.bobConversation).pinnedMessageIDs, [
            chat.bobMessage,
        ])

        try await bob.sender.sendPin(conversationID: chat.bobConversation, messageID: chat.bobMessage, unpin: true)
        _ = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))

        XCTAssertEqual(try alice.messages.snapshot(conversationID: chat.aliceConversation).pinnedMessageIDs, [])
    }

    func testOwnEditsAreRefusedForAPeersMessage() async throws {
        let chat = try await chat()

        do {
            try await chat.bob.sender.sendEdit(
                conversationID: chat.bobConversation,
                messageID: chat.bobMessage,
                body: "not mine"
            )
            XCTFail("an edit of the peer's message was sent")
        } catch {
            XCTAssertEqual(error, .editNotAllowed)
        }
        XCTAssertEqual(chat.bob.server.requests(chat.bob.putMessages(to: chat.alice.aci)).count, 1, "only the receipt")
    }
}

/// Thrown (after an `XCTFail`) when a fixture step yields the wrong outcome, so the test fails rather than skips.
private struct UnexpectedOutcome: Error, CustomStringConvertible {
    let description: String
}
