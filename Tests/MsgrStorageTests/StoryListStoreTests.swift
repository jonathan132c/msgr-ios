import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.16-IOS: `StoryListStore` — the `storyLists` stored format's producer (`createList`) and its readers
/// (`lists`, `members`), plus the people a list may hold (`peers`).
final class StoryListStoreTests: XCTestCase {
    private static let own = "00000000-0000-4000-8000-000000000001"
    private static let mara = "00000000-0000-4000-8000-000000000011"
    private static let jonas = "00000000-0000-4000-8000-000000000012"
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

    private func store() throws -> StoryListStore {
        try StoryListStore(database: XCTUnwrap(database), now: { 1_767_312_000_000 })
    }

    func testACreatedListRoundTripsWithItsTrimmedNameAndMembers() throws {
        let store = try store()

        let created = try store.createList(name: "  Close friends ", acis: [Self.jonas, Self.mara.uppercased()])

        XCTAssertEqual(created.name, "Close friends")
        XCTAssertEqual(created.memberCount, 2)
        XCTAssertEqual(created.id, created.id.lowercased())
        XCTAssertEqual(try store.lists(), [created])
        XCTAssertEqual(try store.members(listID: created.id.uppercased()), [Self.mara, Self.jonas].sorted())
        let createdAt = try XCTUnwrap(database).queue.read { db in
            try Int64.fetchOne(db, sql: "SELECT created_at FROM story_lists")
        }
        XCTAssertEqual(createdAt, 1_767_312_000_000)
    }

    func testAMemberGivenTwiceIsStoredOnce() throws {
        let created = try store().createList(name: "Family", acis: [Self.mara, Self.mara.uppercased()])
        XCTAssertEqual(created.memberCount, 1)
        XCTAssertEqual(try store().members(listID: created.id), [Self.mara])
    }

    func testABlankNameOrNoPeopleOrANonUUIDIsRefusedAndNothingIsWritten() throws {
        let store = try store()
        XCTAssertThrowsError(try store.createList(name: "  \n", acis: [Self.mara])) {
            XCTAssertEqual($0 as? MsgrStorageError, .invalidStoryList)
        }
        XCTAssertThrowsError(try store.createList(name: "Close friends", acis: [])) {
            XCTAssertEqual($0 as? MsgrStorageError, .invalidStoryList)
        }
        XCTAssertThrowsError(try store.createList(name: "Close friends", acis: [Self.mara, "not-an-aci"])) {
            XCTAssertEqual($0 as? MsgrStorageError, .invalidAci)
        }
        XCTAssertEqual(try store.lists(), [])
    }

    func testAnUnknownListHasNoMembers() throws {
        XCTAssertNil(try store().members(listID: UUID().uuidString))
    }

    func testListsAreOrderedByName() throws {
        let store = try store()
        let tenants = try store.createList(name: "tenants", acis: [Self.mara])
        let close = try store.createList(name: "Close friends", acis: [Self.mara, Self.jonas])
        XCTAssertEqual(try store.lists().map(\.name), [close.name, tenants.name])
    }

    /// The editor's people: accepted, unblocked direct chats only, by name, never this account or a request.
    func testPeersAreTheAcceptedUnblockedDirectChatsByName() throws {
        let conversations = try ConversationStore(database: XCTUnwrap(database))
        try conversations.insertConversation(NewConversation(
            id: "m", kind: .direct, title: "Mara Okafor", recipientAci: Self.mara
        ))
        try conversations.insertConversation(NewConversation(
            id: "j", kind: .direct, title: "Jonas Reyes", recipientAci: Self.jonas
        ))
        try conversations.insertConversation(NewConversation(
            id: "p", kind: .direct, title: "Pending", recipientAci: "00000000-0000-4000-8000-000000000013",
            isMessageRequest: true
        ))
        try conversations.insertConversation(NewConversation(
            id: "b", kind: .direct, title: "Blocked", recipientAci: "00000000-0000-4000-8000-000000000014"
        ))
        try conversations.setBlocked(true, conversationID: "b")
        try conversations.insertConversation(NewConversation(
            id: "o", kind: .direct, title: nil, recipientAci: Self.own
        ))

        let peers = try store().peers(excludingAci: Self.own)

        XCTAssertEqual(peers, [
            StoryListPeer(aci: Self.jonas, name: "Jonas Reyes"), StoryListPeer(aci: Self.mara, name: "Mara Okafor"),
        ])
    }
}
