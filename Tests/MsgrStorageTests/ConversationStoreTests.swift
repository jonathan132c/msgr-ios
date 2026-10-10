import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.5-IOS: the chat list's store over a real encrypted database on a temp path.
final class ConversationStoreTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func requireStore() throws -> ConversationStore {
        try XCTUnwrap(store)
    }

    // MARK: - Note to Self and direct conversations

    func testEnsureNoteToSelfIsIdempotentAndPinned() throws {
        let store = try requireStore()
        try store.ensureNoteToSelf()
        try store.ensureNoteToSelf()

        let entries = try store.snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.count, 1)
        let note = try XCTUnwrap(entries.first)
        XCTAssertEqual(note.id, ConversationStore.noteToSelfID)
        XCTAssertEqual(note.kind, .noteToSelf)
        XCTAssertEqual(note.title, "Note to Self")
        XCTAssertTrue(note.pinned)
    }

    func testASecondNoteToSelfIsRefusedByTheSchema() throws {
        let store = try requireStore()
        try store.ensureNoteToSelf()

        XCTAssertThrowsError(
            try store.insertConversation(NewConversation(id: "another-note", kind: .noteToSelf, title: "Notes"))
        ) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
    }

    func testOpenOrCreateDirectConversationIsIdempotentPerAci() throws {
        let store = try requireStore()
        let aci = "8C4A2E6B-1F3D-4A5B-9C7D-0E1F2A3B4C5D"

        let first = try store.openOrCreateDirectConversation(aci: aci)
        let second = try store.openOrCreateDirectConversation(aci: aci.lowercased())
        let other = try store.openOrCreateDirectConversation(aci: UUID().uuidString)

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(try store.snapshot(ChatListQuery()).entries.count, 2)
        let stored = try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(db, sql: "SELECT recipient_aci FROM conversations WHERE id = ?", arguments: [first])
        }
        XCTAssertEqual(stored, aci.lowercased())
    }

    func testOpenOrCreateDirectConversationRefusesANonUUID() throws {
        let store = try requireStore()
        for bad in ["", "+15550101234", "not-an-aci", "8C4A2E6B-1F3D-4A5B-9C7D"] {
            XCTAssertThrowsError(try store.openOrCreateDirectConversation(aci: bad), bad) { error in
                XCTAssertEqual(error as? MsgrStorageError, .invalidAci)
            }
        }
        XCTAssertEqual(try store.snapshot(ChatListQuery()).entries, [])
    }

    // MARK: - Folders

    func testCreateFolderTrimsAndAppendsInPositionOrder() throws {
        let store = try requireStore()
        let work = try store.createFolder(name: "  Work ")
        let family = try store.createFolder(name: "Family")

        XCTAssertEqual(work.name, "Work")
        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders, [work, family])
        XCTAssertLessThan(work.position, family.position)
    }

    func testCreateFolderRefusesABlankOrCaseInsensitivelyTakenName() throws {
        let store = try requireStore()
        try store.createFolder(name: "Work")

        XCTAssertThrowsError(try store.createFolder(name: "   ")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .invalidFolderName)
        }
        XCTAssertThrowsError(try store.createFolder(name: " wORK")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .folderNameTaken)
        }
        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders.map(\.name), ["Work"])
    }

    func testAssignSetsAndClearsTheFolderAndTheFolderFilterFollows() throws {
        let store = try requireStore()
        let work = try store.createFolder(name: "Work")
        try store.insertConversation(NewConversation(id: "a", kind: .direct, title: "A"))
        try store.insertConversation(NewConversation(id: "b", kind: .direct, title: "B"))

        try store.assign(conversationID: "a", toFolder: work.id)
        XCTAssertEqual(try store.snapshot(ChatListQuery(folderID: work.id)).entries.map(\.id), ["a"])

        try store.assign(conversationID: "a", toFolder: nil)
        XCTAssertEqual(try store.snapshot(ChatListQuery(folderID: work.id)).entries, [])
        XCTAssertThrowsError(try store.assign(conversationID: "a", toFolder: "no-such-folder"))
        XCTAssertThrowsError(try store.assign(conversationID: "missing", toFolder: work.id))
    }

    // MARK: - Ordering, trigger, filters

    func testTheTriggerMovesLastMessageAtOnlyForward() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "a", kind: .direct, title: "A"))

        try store.insertMessage(NewMessage(id: "m1", conversationID: "a", timestamp: 2000, body: "new"))
        try store.insertMessage(NewMessage(id: "m0", conversationID: "a", timestamp: 1000, body: "old"))

        let entry = try XCTUnwrap(store.snapshot(ChatListQuery()).entries.first)
        XCTAssertEqual(entry.lastMessageAt, 2000, "an older message moved last_message_at backwards")
        XCTAssertEqual(entry.latestBody, "new", "the preview is the newest message, not the last inserted")
    }

    func testOrderIsPinnedFirstThenNewestFirstWithNoMessageLast() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "old", kind: .direct, title: "Old"))
        try store.insertConversation(NewConversation(id: "new", kind: .direct, title: "New"))
        try store.insertConversation(NewConversation(id: "empty", kind: .direct, title: "Empty"))
        try store.insertConversation(NewConversation(id: "pinned-old", kind: .group, title: "P", pinned: true))
        try store.insertMessage(NewMessage(id: "1", conversationID: "old", timestamp: 100, body: "x"))
        try store.insertMessage(NewMessage(id: "2", conversationID: "new", timestamp: 300, body: "y"))
        try store.insertMessage(NewMessage(id: "3", conversationID: "pinned-old", timestamp: 50, body: "z"))

        XCTAssertEqual(
            try store.snapshot(ChatListQuery()).entries.map(\.id),
            ["pinned-old", "new", "old", "empty"]
        )
    }

    func testUnreadFilterKeepsOnlyUnreadConversations() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "read", kind: .direct, title: "Read"))
        try store.insertConversation(NewConversation(id: "unread", kind: .direct, title: "Unread", unreadCount: 4))

        let entries = try store.snapshot(ChatListQuery(unreadOnly: true)).entries
        XCTAssertEqual(entries.map(\.id), ["unread"])
        XCTAssertEqual(entries.first?.unreadCount, 4)
    }

    func testSearchMatchesTitleLatestBodyAndDraftCaseInsensitively() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "title", kind: .group, title: "Tenants Union"))
        try store.insertConversation(NewConversation(id: "body", kind: .direct, title: "Dad"))
        try store.insertConversation(NewConversation(id: "draft", kind: .direct, title: "Priya", draft: "rent is due"))
        try store.insertConversation(NewConversation(id: "none", kind: .direct, title: "Jonas"))
        try store.insertMessage(NewMessage(id: "1", conversationID: "body", timestamp: 1, body: "Ask the TENANT"))
        try store.insertMessage(NewMessage(id: "2", conversationID: "none", timestamp: 2, body: "Missed call"))

        XCTAssertEqual(try Set(store.snapshot(ChatListQuery(search: "tenant")).entries.map(\.id)), ["title", "body"])
        XCTAssertEqual(try store.snapshot(ChatListQuery(search: " RENT ")).entries.map(\.id), ["draft"])
        XCTAssertEqual(try store.snapshot(ChatListQuery(search: "   ")).entries.count, 4, "a blank search is no search")
    }

    func testSearchEscapesLikeWildcards() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "plain", kind: .direct, title: "Plain"))
        try store.insertConversation(NewConversation(id: "percent", kind: .direct, title: "100% sure"))
        try store.insertConversation(NewConversation(id: "under", kind: .direct, title: "snake_case"))
        try store.insertConversation(NewConversation(id: "slash", kind: .direct, title: "back\\slash"))

        XCTAssertEqual(try store.snapshot(ChatListQuery(search: "%")).entries.map(\.id), ["percent"])
        XCTAssertEqual(try store.snapshot(ChatListQuery(search: "_")).entries.map(\.id), ["under"])
        XCTAssertEqual(try store.snapshot(ChatListQuery(search: "\\")).entries.map(\.id), ["slash"])
        XCTAssertEqual(ConversationStore.escapeLike("a%b_c\\d"), "a\\%b\\_c\\\\d")
    }

    func testMessageRequestsAreCountedNotListed() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "friend", kind: .direct, title: "Friend"))
        try store.insertConversation(
            NewConversation(id: "stranger", kind: .direct, title: "Stranger", unreadCount: 1, isMessageRequest: true)
        )

        let snapshot = try store.snapshot(ChatListQuery())
        XCTAssertEqual(snapshot.entries.map(\.id), ["friend"])
        XCTAssertEqual(snapshot.requestCount, 1)
        XCTAssertEqual(try store.snapshot(ChatListQuery(unreadOnly: true)).entries, [])
        XCTAssertEqual(try store.snapshot(ChatListQuery(search: "stranger")).entries, [])
    }

    // MARK: - Observation

    /// The observation emits the current list, then again after a write from another thread — awaited on the
    /// snapshot itself, bounded at 1 s.
    func testChatListEmitsAgainAfterABackgroundWrite() async throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "a", kind: .direct, title: "A"))
        let initial = expectation(description: "initial snapshot without a message")
        let updated = expectation(description: "snapshot carrying the background write")
        let stream = store.chatList(ChatListQuery())
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                let entry = snapshot.entries.first
                if !sawInitial, entry?.latestBody == nil {
                    sawInitial = true
                    initial.fulfill()
                } else if entry?.latestBody == "hi", entry?.lastMessageAt == 42 {
                    updated.fulfill()
                    return
                }
            }
        }
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 1)

        DispatchQueue.global().async {
            try? store.insertMessage(NewMessage(id: "m", conversationID: "a", timestamp: 42, body: "hi"))
        }

        await fulfillment(of: [updated], timeout: 1)
    }
}
