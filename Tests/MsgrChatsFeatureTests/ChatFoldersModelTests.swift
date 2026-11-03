import Foundation
import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.18-IOS: the Chat folders screen's model path — `ChatListModel` over a real encrypted database seeded with
/// the Chat folders artboard (`ChatListFixture.seedFolders`: Work 6, Family 3). Every wait is on the model's own
/// observed change, bounded at 1 s (10 s for the first, store-opening load); persistence is read back from the store,
/// never from the model.
@MainActor
final class ChatFoldersModelTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?
    private var model: ChatListModel?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatFoldersModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedFolders(into: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        self.store = store
        model = ChatListModel(makeStore: { store }, sleep: { _ in })
        RecordingURLProtocol.reset()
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
        // The first load opens the encrypted store off the main actor (SQLCipher keying), which a loaded host can
        // starve well past 1 s; the wait still returns on the model's own change, so the wider bound costs nothing
        // when it holds (as FolderChipActionTests / FolderChipMenuRenderTests already do for the same load).
        await waitUntil("the folders load", timeout: 10) { model.phase == .ready && model.folders.count == 2 }
        return model
    }

    private func storedNames() throws -> [String] {
        try XCTUnwrap(store).snapshot(ChatListQuery()).folders.map(\.name)
    }

    // MARK: - AC2: names and counts

    func testTheSeededFoldersCarryTheirChatCounts() async throws {
        let model = try await started()

        XCTAssertEqual(model.folders.map(\.name), ChatListFixture.foldersNames)
        XCTAssertEqual(
            model.folders.map(\.chatCount),
            ChatListFixture.foldersNames.map { ChatListFixture.foldersCounts[$0] ?? -1 }
        )
        XCTAssertEqual(model.folders.map(\.chatCount), [6, 3])
    }

    // MARK: - AC3: onMove persists

    func testMovingWorkBelowFamilyStoresTheOrderAndTheChipsFollow() async throws {
        let model = try await started()

        // SwiftUI's onMove for dragging the first of two rows to the end: from {0} to offset 2.
        try model.moveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 2)

        XCTAssertEqual(try storedNames(), ["Family", "Work"], "the move was not stored")
        XCTAssertEqual(try XCTUnwrap(store).snapshot(ChatListQuery()).folders.map(\.position), [0, 1])
        await waitUntil("the observed folders follow the stored order") {
            model.folders.map(\.name) == ["Family", "Work"]
        }
        XCTAssertEqual(model.folders.map(\.chatCount), [3, 6], "the counts did not travel with their folders")
    }

    func testOnMoveOffsetsMapLikeSwiftUIs() async throws {
        let model = try await started()
        _ = try model.createFolder(name: "Trips")
        await waitUntil("Trips is observed") { model.folders.map(\.name) == ["Work", "Family", "Trips"] }

        // Last to first: from {2} to offset 0.
        try model.moveFolders(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(try storedNames(), ["Trips", "Work", "Family"])
        await waitUntil("observed") { model.folders.map(\.name) == ["Trips", "Work", "Family"] }

        // First to the middle: from {0} to offset 2 lands after Work.
        try model.moveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(try storedNames(), ["Work", "Trips", "Family"])
    }

    func testAMoveOntoItselfWritesNothingAndABadOffsetIsRefused() async throws {
        let model = try await started()

        try model.moveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 0)
        try model.moveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 1)
        XCTAssertEqual(try storedNames(), ["Work", "Family"])

        XCTAssertThrowsError(try model.moveFolders(fromOffsets: IndexSet(integer: 5), toOffset: 0)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
        XCTAssertThrowsError(try model.moveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 3))
        XCTAssertEqual(try storedNames(), ["Work", "Family"])
    }

    func testTheHandlesMoveUpAndMoveDownActionsStepOnePlaceAndStopAtTheEnds() async throws {
        let model = try await started()
        let work = try XCTUnwrap(model.folders.first)

        try model.moveFolder(id: work.id, by: -1)
        XCTAssertEqual(try storedNames(), ["Work", "Family"], "Move up past the top moved something")

        try model.moveFolder(id: work.id, by: 1)
        XCTAssertEqual(try storedNames(), ["Family", "Work"])
        await waitUntil("observed") { model.folders.map(\.name) == ["Family", "Work"] }

        try model.moveFolder(id: work.id, by: 1)
        XCTAssertEqual(try storedNames(), ["Family", "Work"], "Move down past the bottom moved something")

        try model.moveFolder(id: work.id, by: -1)
        XCTAssertEqual(try storedNames(), ["Work", "Family"])
    }

    // MARK: - MSGR-11.50-IOS: a refused reorder is surfaced, never swallowed

    func testAReorderTheStoreRefusesIsSurfacedAndChangesNothing() async throws {
        let model = try await started()
        let store = try XCTUnwrap(store)
        // Freeze the model's list (no observation catches up), then delete Family behind it: the model still offers
        // Work and Family, so the drag it reports names a folder the store no longer has.
        model.stop()
        let family = try XCTUnwrap(model.folders.first { $0.name == "Family" })
        try store.deleteFolder(id: family.id)
        XCTAssertFalse(model.folderReorderFailed)

        model.attemptMoveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 2)

        XCTAssertTrue(model.folderReorderFailed, "the refused reorder was swallowed")
        XCTAssertEqual(model.folders.map(\.name), ["Work", "Family"], "a refused reorder changed the shown order")
        XCTAssertEqual(try storedNames(), ["Work"], "a refused reorder wrote something")
    }

    func testAMoveActionTheStoreRefusesIsSurfacedToo() async throws {
        let model = try await started()
        model.stop()
        let work = try XCTUnwrap(model.folders.first { $0.name == "Work" })
        let family = try XCTUnwrap(model.folders.first { $0.name == "Family" })
        try XCTUnwrap(store).deleteFolder(id: family.id)

        model.attemptMoveFolder(id: work.id, by: 1)

        XCTAssertTrue(model.folderReorderFailed, "the refused Move down was swallowed")
        XCTAssertEqual(try storedNames(), ["Work"])
    }

    func testBadOffsetsAreSurfacedAndTheNextGoodMoveClearsTheFailure() async throws {
        let model = try await started()

        model.attemptMoveFolders(fromOffsets: IndexSet(integer: 5), toOffset: 0)
        XCTAssertTrue(model.folderReorderFailed, "bad offsets were swallowed")
        XCTAssertEqual(try storedNames(), ["Work", "Family"])

        model.attemptMoveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertFalse(model.folderReorderFailed, "a successful move kept the failure")
        XCTAssertEqual(try storedNames(), ["Family", "Work"])

        model.attemptMoveFolders(fromOffsets: IndexSet(integer: 0), toOffset: 9)
        XCTAssertTrue(model.folderReorderFailed)
        model.dismissFolderReorderFailure()
        XCTAssertFalse(model.folderReorderFailed, "leaving the screen kept the failure")
    }

    func testASuccessfulMoveRaisesNoFailure() async throws {
        let model = try await started()
        let work = try XCTUnwrap(model.folders.first)

        model.attemptMoveFolder(id: work.id, by: 1)
        model.attemptMoveFolder(id: work.id, by: 1)

        XCTAssertFalse(model.folderReorderFailed, "a move past the end is a no-op, not a failure")
        XCTAssertEqual(try storedNames(), ["Family", "Work"])
    }

    // MARK: - AC4: rename and create

    func testRenamingWorkKeepsItsSixChatsUnderTheRenamedChip() async throws {
        let model = try await started()
        let work = try XCTUnwrap(model.folders.first { $0.name == "Work" })

        try model.renameFolder(id: work.id, to: "Projects")

        XCTAssertEqual(try storedNames(), ["Projects", "Family"])
        await waitUntil("the chip reads the new name") { model.folders.map(\.name) == ["Projects", "Family"] }
        model.select(.folder(work.id))
        await waitUntil("the renamed chip still lists Work's six chats") { model.rows.count == 6 }
        XCTAssertEqual(Set(model.rows.map(\.id)), Set((1 ... 6).map { "work-\($0)" }))
    }

    func testRenameSurfacesTheSheetsErrors() async throws {
        let model = try await started()
        let work = try XCTUnwrap(model.folders.first { $0.name == "Work" })

        XCTAssertThrowsError(try model.renameFolder(id: work.id, to: "family")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .folderNameTaken)
        }
        XCTAssertThrowsError(try model.renameFolder(id: work.id, to: "  ")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .invalidFolderName)
        }
        XCTAssertEqual(try storedNames(), ["Work", "Family"])
    }

    func testACreatedFolderAppearsLastWithNoChats() async throws {
        let model = try await started()

        try model.createFolder(name: "Errands")

        await waitUntil("the new folder is observed") { model.folders.map(\.name) == ["Work", "Family", "Errands"] }
        XCTAssertEqual(model.folders.last?.chatCount, 0)
    }

    // MARK: - MSGR-4.15-IOS AC4: the selected chip falls back to All

    func testDeletingTheSelectedFolderSelectsAll() async throws {
        let model = try await started()
        let work = try XCTUnwrap(model.folders.first { $0.name == "Work" })
        model.select(.folder(work.id))
        await waitUntil("Work's chip lists its six chats") { model.rows.count == 6 }

        model.folderStore.requestDelete(work)
        try model.folderStore.confirmDelete()

        XCTAssertEqual(model.filter, .all, "the deleted folder is still the selected chip")
        XCTAssertEqual(model.folders.map(\.name), ["Family"], "the deleted folder's chip is still shown")
        await waitUntil("All lists every chat again, Work's six included") {
            Set((1 ... 6).map { "work-\($0)" }).isSubset(of: Set(model.rows.map(\.id)))
        }
        XCTAssertEqual(try storedNames(), ["Family"])
    }

    func testDeletingAFolderThatIsNotSelectedKeepsTheSelection() async throws {
        let model = try await started()
        let family = try XCTUnwrap(model.folders.first { $0.name == "Family" })
        model.select(.unread)

        try model.folderStore.delete(family)

        XCTAssertEqual(model.filter, .unread, "deleting an unselected folder changed the selected chip")
        await waitUntil("the observation drops Family") { model.folders.map(\.name) == ["Work"] }

        let work = try XCTUnwrap(model.folders.first)
        model.select(.folder(work.id))
        XCTAssertThrowsError(try model.folderStore.delete(family)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
        XCTAssertEqual(model.filter, .folder(work.id), "a refused delete moved the selection")
    }

    // MARK: - AC5: local only

    func testCreateRenameAndReorderMakeNoNetworkRequest() async throws {
        XCTAssertTrue(URLProtocol.registerClass(RecordingURLProtocol.self))
        defer { URLProtocol.unregisterClass(RecordingURLProtocol.self) }
        let model = try await started()

        let trips = try model.createFolder(name: "Trips")
        try model.renameFolder(id: trips.id, to: "Holidays")
        await waitUntil("the folders are observed") { model.folders.map(\.name) == ["Work", "Family", "Holidays"] }
        try model.moveFolders(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        await waitUntil("the reorder is observed") { model.folders.map(\.name) == ["Holidays", "Work", "Family"] }

        XCTAssertEqual(try storedNames(), ["Holidays", "Work", "Family"])
        XCTAssertEqual(
            RecordingURLProtocol.requests.compactMap { $0.url?.absoluteString },
            [],
            "a folder write reached for the network"
        )
    }
}
