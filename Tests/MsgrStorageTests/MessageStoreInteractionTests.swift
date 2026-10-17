import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.7-IOS: reactions, edits, pins, message requests, blocks and reports over a real encrypted temp database.
final class MessageStoreInteractionTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let me = "00000000-0000-4000-8000-000000000001"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func count(_ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try XCTUnwrap(database).queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? -1 }
    }

    /// An accepted chat with the peer holding outgoing texts at `timestamps`.
    private func chat(outgoing timestamps: [Int64]) throws -> (conversation: String, messages: [String]) {
        let conversation = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        let ids = try timestamps.map { timestamp in
            try XCTUnwrap(store).insertOutgoing(
                conversationID: conversation,
                body: "m\(timestamp)",
                quote: nil,
                timestamp: timestamp
            )
        }
        return (conversation, ids)
    }

    // MARK: - Pins (AC3)

    func testAFourthPinReleasesTheOldestAndThreeRemain() throws {
        let store = try XCTUnwrap(store)
        let (conversation, ids) = try chat(outgoing: [1, 2, 3, 4])

        for (offset, id) in ids.enumerated() {
            try store.recordOwnPin(messageID: id, unpin: false, at: 100 + Int64(offset))
        }

        let pinned = try store.snapshot(conversationID: conversation).pinnedMessageIDs
        XCTAssertEqual(pinned, [ids[3], ids[2], ids[1]], "most recent first; the oldest pin was released")
        XCTAssertEqual(try count("SELECT count(*) FROM pins WHERE conversation_id = ?", [conversation]), 3)
    }

    func testAPeersFourthPinAlsoReleasesTheOldest() throws {
        let store = try XCTUnwrap(store)
        let (conversation, ids) = try chat(outgoing: [1, 2, 3, 4])

        for (offset, timestamp) in [Int64(1), 2, 3, 4].enumerated() {
            try store.apply(
                .pin(
                    target: InteractionTarget(timestamp: timestamp, authorAci: Self.me),
                    unpin: false,
                    timestamp: 50 + Int64(offset)
                ),
                guid: "pin-\(timestamp)",
                sourceAci: Self.peer,
                sourceDeviceId: 1,
                receivedAt: 60
            )
        }

        XCTAssertEqual(try store.snapshot(conversationID: conversation).pinnedMessageIDs, [ids[3], ids[2], ids[1]])
    }

    // MARK: - Reactions

    func testOwnAndPeerReactionsGroupPerEmojiAndOwnIsMarkedMine() throws {
        let store = try XCTUnwrap(store)
        let (conversation, ids) = try chat(outgoing: [1])

        try store.recordOwnReaction(messageID: ids[0], emoji: "👍", remove: false, localAci: Self.me, at: 5)
        try store.apply(
            .reaction(
                target: InteractionTarget(timestamp: 1, authorAci: Self.me),
                emoji: "👍",
                remove: false,
                timestamp: 6
            ),
            guid: "r-1",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 7
        )

        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.reactions, [MessageReaction(emoji: "👍", count: 2, includesMine: true)])
    }

    func testInvalidReactionsCannotEnterStorageOrRemoveAnExistingReaction() throws {
        let store = try XCTUnwrap(store)
        let (conversation, ids) = try chat(outgoing: [1])
        for (index, emoji) in ["Read · 14:02", String(repeating: "👍", count: 1000)].enumerated() {
            let outcome = try store.apply(
                .reaction(
                    target: InteractionTarget(timestamp: 1, authorAci: Self.me),
                    emoji: emoji,
                    remove: false,
                    timestamp: 6
                ),
                guid: "invalid-\(index)", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 7
            )
            XCTAssertEqual(outcome, .ignored)
            XCTAssertTrue(try store.isProcessed(guid: "invalid-\(index)"))
            XCTAssertThrowsError(try store.recordOwnReaction(
                messageID: ids[0], emoji: emoji, remove: false, localAci: Self.me, at: 8
            )) { XCTAssertEqual($0 as? MsgrStorageError, .invalidReaction) }
        }
        XCTAssertTrue(try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first).reactions.isEmpty)
        try store.recordOwnReaction(messageID: ids[0], emoji: "👍", remove: false, localAci: Self.me, at: 9)
        XCTAssertThrowsError(try store.recordOwnReaction(
            messageID: ids[0], emoji: "invalid", remove: true, localAci: Self.me, at: 10
        ))
        XCTAssertEqual(try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first).reactions.count, 1)
    }

    // MARK: - Edits

    func testAnOwnEditKeepsTheOldBodyAndIsRefusedAfter24Hours() throws {
        let store = try XCTUnwrap(store)
        let (conversation, ids) = try chat(outgoing: [1000])

        try store.recordOwnEdit(messageID: ids[0], body: "fixed", at: 1000 + MessageStore.editWindow)

        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.body, "fixed")
        XCTAssertEqual(message.editedAt, 1000 + MessageStore.editWindow)
        XCTAssertEqual(try store.editHistory(messageID: ids[0]), ["m1000"])
        XCTAssertThrowsError(try store.recordOwnEdit(
            messageID: ids[0],
            body: "late",
            at: 1001 + MessageStore.editWindow
        )) {
            XCTAssertEqual($0 as? MsgrStorageError, .editNotAllowed)
        }
    }

    /// A hostile sender claims an in-window edit timestamp, but the edit reaches this device 30 days after the
    /// original did: the receiver's own clock refuses it, the body is untouched and a Dropped content row is kept.
    func testAnIncomingEditArrivingLongAfterTheOriginalIsDroppedWhateverTimestampTheSenderClaims() throws {
        let store = try XCTUnwrap(store)
        let original = try store.apply(
            .text(timestamp: 1000, body: "hi", quote: nil),
            guid: "g-original",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedText(messageID, conversation) = original else {
            return XCTFail("unexpected \(original)")
        }
        let thirtyDays: Int64 = 30 * 24 * 60 * 60 * 1000

        let outcome = try store.apply(
            .edit(targetTimestamp: 1000, body: "rewritten", timestamp: 1001),
            guid: "g-edit",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000 + thirtyDays
        )

        guard case .storedDroppedContent = outcome else { return XCTFail("unexpected \(outcome)") }
        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first { $0.id == messageID })
        XCTAssertEqual(message.body, "hi")
        XCTAssertNil(message.editedAt)
        XCTAssertEqual(try store.editHistory(messageID: messageID), [])
    }

    /// An honest in-window edit held on the server while this device was offline still applies up to `editWindow` +
    /// `editArrivalSlack` after the original's receipt, and not one millisecond later.
    func testAnIncomingEditArrivingWithinTheSlackAppliesAndOneMillisecondLaterIsDropped() throws {
        let store = try XCTUnwrap(store)
        let original = try store.apply(
            .text(timestamp: 1000, body: "hi", quote: nil),
            guid: "g-original",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedText(messageID, _) = original else { return XCTFail("unexpected \(original)") }
        let limit = 1000 + MessageStore.editWindow + MessageStore.editArrivalSlack

        let late = try store.apply(
            .edit(targetTimestamp: 1000, body: "late", timestamp: 2000),
            guid: "g-late",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: limit + 1
        )
        let onTime = try store.apply(
            .edit(targetTimestamp: 1000, body: "fixed", timestamp: 2000),
            guid: "g-on-time",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: limit
        )

        guard case .storedDroppedContent = late else { return XCTFail("unexpected \(late)") }
        XCTAssertEqual(onTime, .editApplied(messageID: messageID))
        XCTAssertEqual(try store.editHistory(messageID: messageID), ["hi"])
    }

    func testDeleteForMeRemovesTheMessageAndItsReactionsAndPin() throws {
        let store = try XCTUnwrap(store)
        let (conversation, ids) = try chat(outgoing: [1])
        try store.recordOwnReaction(messageID: ids[0], emoji: "👍", remove: false, localAci: Self.me, at: 2)
        try store.recordOwnPin(messageID: ids[0], unpin: false, at: 3)

        try store.deleteForMe(messageID: ids[0])

        XCTAssertTrue(try store.snapshot(conversationID: conversation).messages.isEmpty)
        XCTAssertEqual(try count("SELECT count(*) FROM reactions"), 0)
        XCTAssertEqual(try count("SELECT count(*) FROM pins"), 0)
    }

    // MARK: - Requests, blocks, reports

    func testAnIncomingTextFromAStrangerIsAPendingRequestOnlyTheRequestsListShows() throws {
        let store = try XCTUnwrap(store)
        let conversations = try XCTUnwrap(conversations)

        let outcome = try store.apply(
            .text(timestamp: 5, body: "hi", quote: nil),
            guid: "g-1",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 6
        )

        guard case let .storedText(_, conversation) = outcome else { return XCTFail("unexpected \(outcome)") }
        XCTAssertEqual(try store.access(conversationID: conversation).requestState, .pending)
        XCTAssertEqual(try store.snapshot(conversationID: conversation).requestState, .pending)
        let list = try conversations.snapshot(ChatListQuery())
        XCTAssertEqual(list.requestCount, 1)
        XCTAssertFalse(list.entries.contains { $0.id == conversation })
        XCTAssertEqual(try conversations.pendingRequests().map(\.id), [conversation])

        try conversations.acceptRequest(conversationID: conversation)

        XCTAssertTrue(try conversations.snapshot(ChatListQuery()).entries.contains { $0.id == conversation })
        XCTAssertEqual(try conversations.pendingRequests(), [])
    }

    func testAChatTheUserStartedIsAcceptedAndStaysSoWhenThePeerWrites() throws {
        let store = try XCTUnwrap(store)
        let conversation = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)

        try store.apply(
            .text(timestamp: 5, body: "hi", quote: nil),
            guid: "g",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 6
        )

        XCTAssertEqual(try store.access(conversationID: conversation).requestState, .accepted)
    }

    func testReportBlocksDeletesTheMessagesAndRecordsTheReportInOneTransaction() throws {
        let store = try XCTUnwrap(store)
        let conversations = try XCTUnwrap(conversations)
        let outcome = try store.apply(
            .text(timestamp: 5, body: "spam", quote: nil),
            guid: "g-1",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 6
        )
        guard case let .storedText(_, conversation) = outcome else { return XCTFail("unexpected \(outcome)") }

        try conversations.report(conversationID: conversation, reportedAt: 99)

        XCTAssertTrue(try store.isBlocked(aci: Self.peer))
        XCTAssertEqual(try count("SELECT count(*) FROM messages WHERE conversation_id = ?", [conversation]), 0)
        XCTAssertEqual(try count("SELECT count(*) FROM reports WHERE aci = ? AND reported_at = 99", [Self.peer]), 1)
        XCTAssertEqual(try conversations.snapshot(ChatListQuery()).requestCount, 0, "a reported request is gone")
        XCTAssertEqual(try conversations.pendingRequests(), [])
    }

    func testUnblockReturnsAnAcceptedChatToTheList() throws {
        let conversations = try XCTUnwrap(conversations)
        let conversation = try conversations.openOrCreateDirectConversation(aci: Self.peer)

        try conversations.setBlocked(true, conversationID: conversation)
        XCTAssertTrue(try XCTUnwrap(store).snapshot(conversationID: conversation).isBlocked)
        XCTAssertTrue(try conversations.snapshot(ChatListQuery()).entries.contains { $0.id == conversation })

        try conversations.setBlocked(false, conversationID: conversation)
        XCTAssertFalse(try XCTUnwrap(store).isBlocked(aci: Self.peer))
    }
}
