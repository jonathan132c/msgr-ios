import Foundation
@testable import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.12-IOS AC1's model half: the iPad sidebar's Folders rows (`ChatListModel.sidebarFolders`) and the column
/// title (`columnTitle`) over a real encrypted database seeded with the split view artboard (`seedSplitView`: Work 3,
/// Family 2, Friends 1, seven chats, one unread, a request and a request filed under Work). Every wait is on the
/// model's own observed change, bounded.
@MainActor
final class ChatListSidebarFoldersTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?
    private var model: ChatListModel?

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let now = ChatListFixture.artboardNow(calendar: calendar)

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatListSidebarFoldersTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedSplitView(into: store, now: Self.now, calendar: Self.calendar)
        self.store = store
        let now = Self.now
        model = ChatListModel(
            makeStore: { store }, now: { now }, calendar: Self.calendar, locale: Locale(identifier: "en_US_POSIX"),
            sleep: { _ in }
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        store = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ChatListModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the seeded list loads") { model.phase == .ready && model.rows.count == 7 }
        return model
    }

    func testTheSidebarListsAllChatsEveryFolderInStoredOrderThenUnreadEachWithItsCount() async throws {
        let model = try await started()

        let rows = model.sidebarFolders

        XCTAssertEqual(rows.map(\.title), ["All chats", "Work", "Family", "Friends", "Unread"])
        XCTAssertEqual(rows.map(\.count), [7, 3, 2, 1, 1])
        XCTAssertEqual(rows.map(\.identifier), [
            "sidebar-all-chats", "sidebar-folder-Work", "sidebar-folder-Family", "sidebar-folder-Friends",
            "sidebar-unread",
        ])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "two rows share an id")
    }

    func testNoRequestIsCountedInAnyRow() async throws {
        let model = try await started()

        XCTAssertEqual(model.requestCount, 1, "the pending request, never the blocked one filed under Work")
        let work = try XCTUnwrap(model.sidebarFolders.first { $0.title == "Work" })
        XCTAssertEqual(work.count, 3, "the request filed under Work was counted")
        XCTAssertEqual(model.sidebarFolders.first?.count, model.rows.count, "All chats is the list's own length")
    }

    func testEachRowsFilterIsWhatItSelects() async throws {
        let model = try await started()
        let folderFilters = model.folders.map { ChatFilter.folder($0.id) }

        XCTAssertEqual(model.sidebarFolders.map(\.filter), [.all] + folderFilters + [.unread])
        XCTAssertEqual(model.folders.map(\.name), ["Work", "Family", "Friends"])
    }

    func testTheTitleIsAllChatsByDefaultAndFollowsTheSelectedFilter() async throws {
        let model = try await started()
        XCTAssertEqual(model.columnTitle, "All chats")
        let work = try XCTUnwrap(model.sidebarFolders.first { $0.title == "Work" })

        let workChats = try XCTUnwrap(ChatListFixture.splitFolderChatIDs["Work"])
        model.select(work.filter)
        await waitUntil("Work lists only its three chats") { model.rows.map(\.id) == workChats }

        XCTAssertEqual(model.columnTitle, "Work")
        XCTAssertFalse(model.showsRequestRow, "the banner belongs to the unfiltered list")
        model.select(.unread)
        await waitUntil("Unread lists only Mara") { model.rows.map(\.id) == ["mara-okafor"] }
        XCTAssertEqual(model.columnTitle, "Unread")
        model.select(.all)
        await waitUntil("All lists the seven") { model.rows.count == 7 }
        XCTAssertEqual(model.columnTitle, "All chats")
    }

    func testSelectingEachFolderListsExactlyItsChats() async throws {
        let model = try await started()

        for name in ChatListFixture.splitFolderNames {
            let row = try XCTUnwrap(model.sidebarFolders.first { $0.title == name })
            let expected = try XCTUnwrap(ChatListFixture.splitFolderChatIDs[name])
            model.select(row.filter)
            await waitUntil("\(name) lists \(expected)") { model.rows.map(\.id) == expected }
            XCTAssertEqual(model.rows.count, row.count, "\(name)'s count is not what it lists")
        }
    }

    func testARenameFollowsInTheSidebarTheTitleAndTheIdentifier() async throws {
        let model = try await started()
        let work = try XCTUnwrap(model.folders.first { $0.name == "Work" })
        model.select(.folder(work.id))
        await waitUntil("Work is listed") { model.columnTitle == "Work" && model.rows.count == 3 }

        try model.renameFolder(id: work.id, to: "Office")
        await waitUntil("the rename reaches the sidebar") { model.sidebarFolders.map(\.title).contains("Office") }

        XCTAssertEqual(model.columnTitle, "Office", "the open folder's title kept the old name")
        XCTAssertEqual(model.sidebarFolders[1].identifier, "sidebar-folder-Office")
        XCTAssertEqual(model.sidebarFolders[1].count, 3, "a rename changed the count")
        XCTAssertEqual(model.sidebarFolders[1].filter, .folder(work.id), "a rename changed which chats the row lists")
    }

    func testANewFolderAppearsBeforeUnreadAndAFolderOrderFollowsPosition() async throws {
        let model = try await started()

        try model.createFolder(name: "Neighbours")
        await waitUntil("the new folder reaches the sidebar") { model.sidebarFolders.count == 6 }

        XCTAssertEqual(
            model.sidebarFolders.map(\.title),
            ["All chats", "Work", "Family", "Friends", "Neighbours", "Unread"]
        )
        XCTAssertEqual(model.sidebarFolders.last?.count, 1, "Unread stays last")
        XCTAssertEqual(model.sidebarFolders[4].count, 0)
    }

    func testTheUnreadCountFollowsALiveWrite() async throws {
        let model = try await started()
        let store = try XCTUnwrap(store)

        try store.insertConversation(NewConversation(id: "late", kind: .direct, title: "Late", unreadCount: 3))
        await waitUntil("Unread counts the new chat") { model.unreadChatsCount == 2 }

        XCTAssertEqual(model.sidebarFolders.first?.count, 8)
        XCTAssertEqual(model.sidebarFolders.last?.count, 2)
    }

    func testBeforeTheStoreOpensTheSidebarHasZeroCountsAndTheFixedRows() {
        let model = ChatListModel(makeStore: { () throws(MsgrStorageError) -> ConversationStore in
            throw .couldNotOpenDatabase
        })

        XCTAssertEqual(model.sidebarFolders.map(\.title), ["All chats", "Unread"])
        XCTAssertEqual(model.sidebarFolders.map(\.count), [0, 0])
        XCTAssertEqual(model.columnTitle, "All chats")
    }
}
