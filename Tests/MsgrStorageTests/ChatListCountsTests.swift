import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.12-IOS: the iPad sidebar's All chats and Unread counts (`ChatListSnapshot.allChatsCount` /
/// `unreadChatsCount`) over a real encrypted database. They count exactly what the UNFILTERED chat list shows —
/// accepted conversations, a message request never (filed under a folder or not) — read in the same snapshot as the
/// rows, so the sidebar can never disagree with the list.
final class ChatListCountsTests: XCTestCase {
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

    func testAnEmptyStoreCountsZero() throws {
        let snapshot = try requireStore().snapshot(ChatListQuery())

        XCTAssertEqual(snapshot.allChatsCount, 0)
        XCTAssertEqual(snapshot.unreadChatsCount, 0)
    }

    func testAllChatsCountsEveryListedChatIncludingNoteToSelf() throws {
        let store = try requireStore()
        try store.ensureNoteToSelf()
        try store.insertConversation(NewConversation(id: "a", kind: .direct, title: "A"))
        try store.insertConversation(NewConversation(id: "b", kind: .group, title: "B"))

        let snapshot = try store.snapshot(ChatListQuery())

        XCTAssertEqual(snapshot.allChatsCount, 3, "Note to Self, A and B")
        XCTAssertEqual(snapshot.allChatsCount, snapshot.entries.count, "the count is the unfiltered list's own length")
    }

    func testARequestFiledUnderAFolderIsNeverCounted() throws {
        let store = try requireStore()
        let work = try store.createFolder(name: "Work")
        try store.insertConversation(NewConversation(id: "mara", kind: .direct, title: "Mara", folderID: work.id))
        try store.insertConversation(
            NewConversation(
                id: "stranger", kind: .direct, title: nil, unreadCount: 3, folderID: work.id, isMessageRequest: true
            )
        )

        let snapshot = try store.snapshot(ChatListQuery())

        XCTAssertEqual(snapshot.allChatsCount, 1, "the pending request must not be counted")
        XCTAssertEqual(snapshot.unreadChatsCount, 0, "the request's unread messages must not be counted either")
        XCTAssertEqual(snapshot.requestCount, 1)
        XCTAssertEqual(snapshot.folders.first?.chatCount, 1)
    }

    func testUnreadCountsChatsWithAnUnreadMessageNotUnreadMessages() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "read", kind: .direct, title: "Read"))
        try store.insertConversation(NewConversation(id: "one", kind: .direct, title: "One", unreadCount: 1))
        try store.insertConversation(NewConversation(id: "many", kind: .group, title: "Many", unreadCount: 40))

        let snapshot = try store.snapshot(ChatListQuery())

        XCTAssertEqual(snapshot.unreadChatsCount, 2, "two chats have unread messages (41 messages in all)")
        XCTAssertEqual(
            snapshot.unreadChatsCount,
            try store.snapshot(ChatListQuery(unreadOnly: true)).entries.count,
            "the count is what the Unread filter lists"
        )
    }

    func testTheCountsDoNotDependOnTheQueryOrTheSearch() throws {
        let store = try requireStore()
        let work = try store.createFolder(name: "Work")
        try store.insertConversation(
            NewConversation(id: "w", kind: .direct, title: "W", unreadCount: 1, folderID: work.id)
        )
        try store.insertConversation(NewConversation(id: "x", kind: .direct, title: "X"))

        for query in [
            ChatListQuery(),
            ChatListQuery(folderID: work.id),
            ChatListQuery(unreadOnly: true),
            ChatListQuery(search: "zzz"),
        ] {
            let snapshot = try store.snapshot(query)
            XCTAssertEqual(snapshot.allChatsCount, 2)
            XCTAssertEqual(snapshot.unreadChatsCount, 1)
        }
    }

    func testABlockedAcceptedConversationFollowsTheListsOwnRule() throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "kept", kind: .direct, title: "Kept"))
        try store.insertConversation(NewConversation(id: "blocked", kind: .direct, title: "Blocked", unreadCount: 2))
        try store.setBlocked(true, conversationID: "blocked")

        let snapshot = try store.snapshot(ChatListQuery())

        XCTAssertEqual(
            snapshot.allChatsCount, snapshot.entries.count,
            "a blocked conversation is counted exactly when the list shows it"
        )
        XCTAssertEqual(snapshot.unreadChatsCount, snapshot.entries.filter { $0.unreadCount > 0 }.count)
    }

    func testTheCountsFollowALiveWrite() async throws {
        let store = try requireStore()
        try store.insertConversation(NewConversation(id: "a", kind: .direct, title: "A"))
        var iterator = store.chatList(ChatListQuery()).makeAsyncIterator()
        let first = try await iterator.next()
        XCTAssertEqual(first?.allChatsCount, 1)

        try store.insertConversation(NewConversation(id: "b", kind: .direct, title: "B", unreadCount: 1))
        let second = try await iterator.next()

        XCTAssertEqual(second?.allChatsCount, 2, "the observation republishes the counts with the rows")
        XCTAssertEqual(second?.unreadChatsCount, 1)
    }
}
