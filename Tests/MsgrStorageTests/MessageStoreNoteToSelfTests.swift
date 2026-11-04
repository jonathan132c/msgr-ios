import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.23-IOS: the storage half of Note to Self — the sender's kind read, and a sent Note to Self text becoming the
/// pinned chat-list row's one-line preview — over a real encrypted temp database.
final class MessageStoreNoteToSelfTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testIsNoteToSelfReadsTheStoredKind() throws {
        let database = try XCTUnwrap(database)
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try conversations.ensureNoteToSelf()
        let direct = try conversations.openOrCreateDirectConversation(aci: UUID().uuidString)

        XCTAssertTrue(try messages.isNoteToSelf(conversationID: ConversationStore.noteToSelfID))
        XCTAssertFalse(try messages.isNoteToSelf(conversationID: direct))
        XCTAssertFalse(try messages.isNoteToSelf(conversationID: "missing"))
        // The peer lookup's contract is unchanged: Note to Self still has no recipient.
        XCTAssertThrowsError(try messages.recipientAci(conversationID: ConversationStore.noteToSelfID)) {
            XCTAssertEqual($0 as? MsgrStorageError, .conversationNotFound)
        }
    }

    func testASentNoteToSelfTextIsThePinnedRowsPreview() throws {
        let database = try XCTUnwrap(database)
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try conversations.ensureNoteToSelf()
        let peer = try conversations.openOrCreateDirectConversation(aci: UUID().uuidString)
        try messages.insertOutgoing(conversationID: peer, body: "later peer text", quote: nil, timestamp: 9000)

        let inserted = try messages.insertOutgoingText(
            conversationID: ConversationStore.noteToSelfID,
            body: "buy stamps",
            quote: nil,
            timestamp: 5000
        )
        try messages.markSent(messageID: inserted.id)

        let entries = try conversations.snapshot(ChatListQuery()).entries
        let note = try XCTUnwrap(entries.first, "the chat list is empty")
        XCTAssertEqual(note.id, ConversationStore.noteToSelfID, "Note to Self is not the first (pinned) row")
        XCTAssertEqual(note.title, ConversationStore.noteToSelfTitle)
        XCTAssertTrue(note.pinned)
        XCTAssertEqual(note.latestBody, "buy stamps")
        XCTAssertEqual(note.lastMessageAt, 5000, "messages_bump_conversation never moved last_message_at")
        let row = try XCTUnwrap(messages.snapshot(conversationID: ConversationStore.noteToSelfID).messages.last)
        XCTAssertEqual(row.status, .sent)
    }
}
