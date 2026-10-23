import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.15-IOS: deleting a folder and undoing it over a real encrypted database on a temp path. Every assertion
/// reads the stored rows back (the `conversations.folder` column, the `folders` table), never the returned values
/// alone; a refused write is proven to have written nothing by comparing the whole folder state before and after.
final class ConversationStoreFolderDeleteTests: XCTestCase {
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

    private struct Seeded {
        let work: ChatFolder
        let family: ChatFolder
        let trips: ChatFolder
    }

    /// Work (first) with six listed chats and a message request, Family with three, Trips with none, and an unfiled
    /// chat.
    private func seed() throws -> Seeded {
        let store = try requireStore()
        let work = try store.createFolder(name: "Work")
        let family = try store.createFolder(name: "Family")
        let trips = try store.createFolder(name: "Trips")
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
            NewConversation(id: "work-request", kind: .direct, title: nil, folderID: work.id, isMessageRequest: true)
        )
        return Seeded(work: work, family: family, trips: trips)
    }

    private static let workMembers = ((1 ... 6).map { "work-\($0)" } + ["work-request"]).sorted()

    /// Every conversation id → its stored folder (nil = none).
    private func storedFiling() throws -> [String: String?] {
        try XCTUnwrap(database).queue.read { db in
            var filing: [String: String?] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, folder FROM conversations") {
                let folder: String? = row["folder"]
                filing[row["id"]] = folder
            }
            return filing
        }
    }

    /// The folders table as (id, name, position, created_at) rows in id order.
    private func storedFolders() throws -> [[String]] {
        try XCTUnwrap(database).queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, position, created_at FROM folders ORDER BY id").map { row in
                let position: Int = row["position"]
                let created: Int64 = row["created_at"]
                return [row["id"], row["name"], String(position), String(created)]
            }
        }
    }

    private func members(of folderID: String) throws -> [String] {
        try storedFiling().filter { $0.value == folderID }.map(\.key).sorted()
    }

    // MARK: - Delete

    func testDeletingTheFirstFolderClearsItsChatsRemovesItsRowAndCompactsPositions() throws {
        let seeded = try seed()
        let work = seeded.work, family = seeded.family, trips = seeded.trips
        let store = try requireStore()
        let conversationsBefore = try storedFiling().keys.sorted()

        let deleted = try store.deleteFolder(id: work.id)

        XCTAssertEqual(deleted.id, work.id)
        XCTAssertEqual(deleted.name, "Work")
        XCTAssertEqual(deleted.position, 0)
        XCTAssertEqual(deleted.conversationIDs, Self.workMembers, "the snapshot is not Work's exact membership")
        XCTAssertEqual(try members(of: work.id), [], "a conversation is still filed under the deleted folder")
        XCTAssertEqual(try storedFiling().keys.sorted(), conversationsBefore, "deleting a folder deleted a chat")
        for id in Self.workMembers {
            XCTAssertEqual(try storedFiling()[id], .some(nil), "\(id) kept a folder")
        }
        XCTAssertEqual(try members(of: family.id).count, 3, "another folder's chats were touched")
        let folders = try store.snapshot(ChatListQuery()).folders
        XCTAssertEqual(folders.map(\.id), [family.id, trips.id])
        XCTAssertEqual(folders.map(\.position), [0, 1], "positions are not compacted to 0 … n-1")
        XCTAssertEqual(
            try store.snapshot(ChatListQuery()).entries.filter { $0.id.hasPrefix("work-") }.count,
            6,
            "Work's six chats are not listed under All"
        )
    }

    func testDeletingAnUnknownFolderWritesNothing() throws {
        _ = try seed()
        let store = try requireStore()
        let filing = try storedFiling()
        let folders = try storedFolders()

        XCTAssertThrowsError(try store.deleteFolder(id: "no-such-folder")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }

        XCTAssertEqual(try storedFiling(), filing)
        XCTAssertEqual(try storedFolders(), folders)
    }

    // MARK: - Restore

    func testRestoreReturnsTheFolderToItsPlaceWithExactlyItsChats() throws {
        let seeded = try seed()
        let work = seeded.work, family = seeded.family, trips = seeded.trips
        let store = try requireStore()
        let foldersBefore = try storedFolders()
        let deleted = try store.deleteFolder(id: work.id)

        let restored = try store.restoreFolder(deleted)

        XCTAssertEqual(restored, ChatFolder(id: work.id, name: "Work", position: 0, chatCount: 6))
        XCTAssertEqual(try store.snapshot(ChatListQuery()).folders.map(\.id), [work.id, family.id, trips.id])
        XCTAssertEqual(try storedFolders(), foldersBefore, "the restored row or the order differs from before")
        XCTAssertEqual(try members(of: work.id), Self.workMembers, "the message request's filing was not restored")
        XCTAssertEqual(try storedFiling()["unfiled"], .some(nil), "an unfiled chat was filed by the undo")
    }

    func testRestoreOfAMiddleFolderReopensItsIndex() throws {
        let seeded = try seed()
        let work = seeded.work, family = seeded.family, trips = seeded.trips
        let store = try requireStore()

        let deleted = try store.deleteFolder(id: family.id)
        XCTAssertEqual(deleted.position, 1)
        try store.restoreFolder(deleted)

        let folders = try store.snapshot(ChatListQuery()).folders
        XCTAssertEqual(folders.map(\.id), [work.id, family.id, trips.id])
        XCTAssertEqual(folders.map(\.position), [0, 1, 2])
        XCTAssertEqual(folders.map(\.chatCount), [6, 3, 0])
    }

    func testRestoreAfterTheSameNameWasTakenWritesNothing() throws {
        let work = try seed().work
        let store = try requireStore()
        let deleted = try store.deleteFolder(id: work.id)
        _ = try store.createFolder(name: "WORK")
        let filing = try storedFiling()
        let folders = try storedFolders()

        XCTAssertThrowsError(try store.restoreFolder(deleted)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .folderNameTaken)
        }

        XCTAssertEqual(try storedFiling(), filing)
        XCTAssertEqual(try storedFolders(), folders)
    }

    func testRestoringTwiceIsRefused() throws {
        let work = try seed().work
        let store = try requireStore()
        let deleted = try store.deleteFolder(id: work.id)
        try store.restoreFolder(deleted)
        let folders = try storedFolders()

        XCTAssertThrowsError(try store.restoreFolder(deleted)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
        XCTAssertEqual(try storedFolders(), folders)
    }

    func testRestoreSkipsAChatDeletedMeanwhileAndReclaimsOneFiledElsewhere() throws {
        let seeded = try seed()
        let work = seeded.work, family = seeded.family
        let store = try requireStore()
        let deleted = try store.deleteFolder(id: work.id)
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "DELETE FROM conversations WHERE id = 'work-1'")
        }
        try store.assign(conversationID: "work-2", toFolder: family.id)

        let restored = try store.restoreFolder(deleted)

        XCTAssertEqual(try members(of: work.id), Self.workMembers.filter { $0 != "work-1" })
        XCTAssertEqual(restored.chatCount, 5)
        XCTAssertFalse(try storedFiling().keys.contains("work-1"), "the undo re-created a deleted chat")
    }
}
