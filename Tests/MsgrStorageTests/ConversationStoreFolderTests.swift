import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.18-IOS: folder counts, rename and reorder over a real encrypted database on a temp path. Persistence is
/// proven by closing the database and opening it again from the same file and key, not by re-reading memory.
final class ConversationStoreFolderTests: XCTestCase {
    private var directory: URL?
    private var keychain = InMemoryKeychain()
    private var database: MsgrDatabase?
    private var store: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        keychain = InMemoryKeychain()
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: keychain)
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

    /// Closes the database and opens the same file again with the same key: what a relaunch reads.
    private func reopened() throws -> ConversationStore {
        try database?.close()
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: keychain)
        self.database = database
        let store = ConversationStore(database: database)
        self.store = store
        return store
    }

    /// Work with six listed chats, Family with three, plus what a count must leave out: an unfiled chat and a message
    /// request filed under Work.
    @discardableResult
    private func seedWorkAndFamily() throws -> (work: ChatFolder, family: ChatFolder) {
        let store = try requireStore()
        let work = try store.createFolder(name: "Work")
        let family = try store.createFolder(name: "Family")
        for index in 1 ... 6 {
            try store.insertConversation(
                NewConversation(id: "work-\(index)", kind: .direct, title: "W\(index)", folderID: work.id)
            )
        }
        for index in 1 ... 3 {
            try store.insertConversation(
                NewConversation(id: "family-\(index)", kind: .group, title: "F\(index)", folderID: family.id)
            )
        }
        try store.insertConversation(NewConversation(id: "unfiled", kind: .direct, title: "U"))
        try store.insertConversation(
            NewConversation(id: "request", kind: .direct, title: nil, folderID: work.id, isMessageRequest: true)
        )
        return (work, family)
    }

    // MARK: - Counts

    func testEachFolderCountsOnlyItsListedChats() throws {
        try seedWorkAndFamily()

        let folders = try requireStore().snapshot(ChatListQuery()).folders

        XCTAssertEqual(folders.map(\.name), ["Work", "Family"])
        XCTAssertEqual(folders.map(\.chatCount), [6, 3], "an unfiled chat or a request filed under Work was counted")
    }

    func testTheCountMatchesWhatTheFolderChipLists() throws {
        let (work, family) = try seedWorkAndFamily()
        let store = try requireStore()

        for folder in [work, family] {
            let listed = try store.snapshot(ChatListQuery(folderID: folder.id)).entries.count
            let counted = try store.snapshot(ChatListQuery()).folders.first { $0.id == folder.id }?.chatCount
            XCTAssertEqual(counted, listed, folder.name)
        }
    }

    func testAssigningAChatMovesItBetweenTheCounts() throws {
        let (_, family) = try seedWorkAndFamily()
        let store = try requireStore()

        try store.assign(conversationID: "work-1", toFolder: family.id)

        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders.map(\.chatCount), [5, 4])
    }

    // MARK: - Rename

    func testRenameKeepsEveryFiledConversationAndPersists() throws {
        let (work, _) = try seedWorkAndFamily()
        let store = try requireStore()

        let renamed = try store.renameFolder(id: work.id, to: "  Projects ")

        XCTAssertEqual(renamed, ChatFolder(id: work.id, name: "Projects", position: work.position, chatCount: 6))
        let relaunched = try reopened()
        let snapshot = try relaunched.snapshot(ChatListQuery())
        XCTAssertEqual(snapshot.folders.map(\.name), ["Projects", "Family"])
        XCTAssertEqual(
            try relaunched.snapshot(ChatListQuery(folderID: work.id)).entries.map(\.id).sorted(),
            (1 ... 6).map { "work-\($0)" },
            "a conversation filed before the rename is no longer under the renamed folder"
        )
        XCTAssertEqual(
            Set(snapshot.entries.filter { $0.id.hasPrefix("work-") }.map(\.folderID)),
            [work.id],
            "every conversation filed under Work points at the renamed folder"
        )
    }

    func testRenameRefusesABlankNameOrAnotherFoldersName() throws {
        let (work, _) = try seedWorkAndFamily()
        let store = try requireStore()

        XCTAssertThrowsError(try store.renameFolder(id: work.id, to: "   ")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .invalidFolderName)
        }
        XCTAssertThrowsError(try store.renameFolder(id: work.id, to: " fAMILY ")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .folderNameTaken)
        }
        XCTAssertThrowsError(try store.renameFolder(id: "no-such-folder", to: "Trips")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders.map(\.name), ["Work", "Family"])
    }

    func testRenamingAFolderToItsOwnNameInAnotherCaseIsAllowed() throws {
        let (work, _) = try seedWorkAndFamily()
        let store = try requireStore()

        try store.renameFolder(id: work.id, to: "WORK")

        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders.map(\.name), ["WORK", "Family"])
    }

    // MARK: - Reorder

    func testReorderRenumbersPositionsContiguouslyAndPersists() throws {
        let (work, family) = try seedWorkAndFamily()
        let trips = try requireStore().createFolder(name: "Trips")
        let store = try requireStore()
        // A gap in the stored positions (from before contiguous renumbering) must not survive a reorder.
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE folders SET position = 7 WHERE id = ?", arguments: [trips.id])
        }

        try store.reorderFolders(ids: [family.id, trips.id, work.id])

        let relaunched = try reopened()
        let folders = try relaunched.snapshot(ChatListQuery()).folders
        XCTAssertEqual(folders.map(\.name), ["Family", "Trips", "Work"])
        XCTAssertEqual(folders.map(\.position), [0, 1, 2])
        XCTAssertEqual(folders.map(\.chatCount), [3, 0, 6], "a reorder changed which chats a folder holds")
    }

    func testReorderRefusesAListThatIsNotEveryFolderOnce() throws {
        let (work, family) = try seedWorkAndFamily()
        let store = try requireStore()

        for bad in [[work.id], [work.id, work.id], [work.id, family.id, "ghost"], [family.id, "ghost"]] {
            XCTAssertThrowsError(try store.reorderFolders(ids: bad), "\(bad)") { error in
                XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
            }
        }
        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders.map(\.name), ["Work", "Family"])
    }

    /// The live observation republishes the new order, so the chip row follows a reorder without a relaunch.
    func testTheObservationRepublishesTheNewOrder() async throws {
        let (work, family) = try seedWorkAndFamily()
        let store = try requireStore()
        let initial = expectation(description: "the initial order Work, Family")
        let flipped = expectation(description: "the stored order Family, Work")
        let stream = store.chatList(ChatListQuery())
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                let names = snapshot.folders.map(\.name)
                if !sawInitial, names == ["Work", "Family"] {
                    sawInitial = true
                    initial.fulfill()
                } else if names == ["Family", "Work"] {
                    flipped.fulfill()
                    return
                }
            }
        }
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 1)

        try store.reorderFolders(ids: [family.id, work.id])

        await fulfillment(of: [flipped], timeout: 1)
    }
}
