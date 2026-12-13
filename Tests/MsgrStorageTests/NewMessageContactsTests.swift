import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.6-IOS: `ConversationStore.newMessageContacts()`, the iPad New message sheet's one narrow read, over a real
/// encrypted database — accepted, unblocked DIRECT conversations only, sorted by title, with the peer's username
/// joined from `peer_profiles`; never a group, Note to Self, a message request or a blocked chat.
final class NewMessageContactsTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        let store = ConversationStore(database: database)
        let people: [(id: String, title: String?)] = [
            ("zed", "zed"), ("mara", "Mara Okafor"), ("dad", "dad"), ("blocked", "Blocked Bo"),
            ("request", "Request Rae"), ("untitled", nil),
        ]
        // Each peer's aci ends in its index, so Mara (1) is 8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a51.
        for (index, person) in people.enumerated() {
            try store.insertConversation(NewConversation(
                id: person.id, kind: .direct, title: person.title,
                recipientAci: "8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a5\(index)", isMessageRequest: person.id == "request"
            ))
        }
        try store.insertConversation(NewConversation(id: "family", kind: .group, title: "Family"))
        try store.setBlocked(true, conversationID: "blocked")
        try database.queue.write { db in
            try db.execute(
                sql: "INSERT INTO peer_profiles (aci, username) VALUES (?, ?)",
                arguments: ["8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a51", "mara.21"]
            )
        }
    }

    override func tearDownWithError() throws {
        try? database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func contacts() throws -> [NewMessageContactRecord] {
        try ConversationStore(database: XCTUnwrap(database)).newMessageContacts()
    }

    /// Only accepted, unblocked DIRECT chats: no group, no Note to Self, no request, no blocked chat — sorted by title
    /// ignoring case, the untitled one last.
    func testOnlyAcceptedUnblockedDirectConversationsAreListedSortedByTitle() throws {
        XCTAssertEqual(try contacts().map(\.id), ["dad", "mara", "zed", "untitled"])
    }

    func testTheUsernameIsJoinedFromThePeerProfile() throws {
        let records = try contacts()
        XCTAssertEqual(
            records.first { $0.id == "mara" },
            NewMessageContactRecord(id: "mara", title: "Mara Okafor", username: "mara.21")
        )
        XCTAssertNil(records.first { $0.id == "dad" }?.username)
    }

    func testAGroupNoteToSelfARequestAndABlockedChatAreNeverListed() throws {
        let ids = try Set(contacts().map(\.id))
        XCTAssertFalse(ids.contains("family"), "a group")
        XCTAssertFalse(ids.contains(ConversationStore.noteToSelfID), "Note to Self")
        XCTAssertFalse(ids.contains("request"), "a message request")
        XCTAssertFalse(ids.contains("blocked"), "a blocked chat")
    }

    func testTheFolderFilterNeverNarrowsTheList() throws {
        let store = try ConversationStore(database: XCTUnwrap(database))
        let folder = try store.createFolder(name: "Work")
        try store.assign(conversationID: "dad", toFolder: folder.id)
        XCTAssertEqual(try contacts().count, 4)
    }
}
