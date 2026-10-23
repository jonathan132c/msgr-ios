import Foundation
import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.15-IOS: `FolderStore`, the one owner of folder delete and undo, over a real encrypted database seeded with
/// the Chat folders artboard (`ChatListFixture.seedFolders`: Work with 6 chats and a message request, Family with 3).
/// The undo window runs on a pinned clock — `SleepGate` parks the 5 s sleep until the test releases it — so expiry,
/// an explicit Undo and a superseding deletion are told apart by the window's own signals (the requested sleep, its
/// cancellation), never by wall time. State is read back from the store, never from FolderStore alone.
@MainActor
final class FolderStoreTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?
    private var gate: SleepGate?
    private var folders: FolderStore?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedFolders(into: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        self.store = store
        let gate = SleepGate()
        self.gate = gate
        folders = FolderStore(makeStore: { store }, sleep: gate.sleeper)
        RecordingURLProtocol.reset()
    }

    override func tearDown() async throws {
        gate?.release()
        folders = nil
        store = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let workIDs = (1 ... 6).map { "work-\($0)" } + ["work-request"]

    private func requireFolders() throws -> FolderStore {
        try XCTUnwrap(folders)
    }

    private func storedFolders() throws -> [ChatFolder] {
        try XCTUnwrap(store).snapshot(ChatListQuery()).folders
    }

    private func folder(_ name: String) throws -> ChatFolder {
        try XCTUnwrap(storedFolders().first { $0.name == name }, "no folder \(name)")
    }

    /// The ids of every conversation filed under `folderID`, the message request included (the chip's query lists
    /// only accepted chats, so the request is read through the requests list).
    private func filed(under folderID: String) throws -> Set<String> {
        let store = try XCTUnwrap(store)
        let listed = try store.snapshot(ChatListQuery(folderID: folderID)).entries.map(\.id)
        let requests = try store.pendingRequests().filter { $0.folderID == folderID }.map(\.id)
        return Set(listed + requests)
    }

    private func allChatIDs() throws -> Set<String> {
        try Set(XCTUnwrap(store).snapshot(ChatListQuery()).entries.map(\.id))
    }

    // MARK: - AC2: Cancel changes nothing

    func testCancelLeavesTheFolderAndAllItsAssignmentsUnchanged() throws {
        let folders = try requireFolders()
        let work = try folder("Work")
        let before = try storedFolders()

        folders.requestDelete(work)
        XCTAssertEqual(folders.pendingDelete, work, "Delete Work did not raise the confirmation")
        folders.cancelDelete()

        XCTAssertNil(folders.pendingDelete)
        XCTAssertNil(folders.toast)
        XCTAssertEqual(try storedFolders(), before, "Cancel changed the folders")
        XCTAssertEqual(try filed(under: work.id), Set(Self.workIDs), "Cancel changed Work's assignments")
        XCTAssertEqual(gate?.requested, [], "Cancel opened an undo window")
    }

    // MARK: - AC3: one transaction, chats kept, toast

    func testConfirmDeletesTheFolderKeepsItsChatsAndShowsTheToast() throws {
        let folders = try requireFolders()
        let work = try folder("Work")
        let family = try folder("Family")
        let chatsBefore = try allChatIDs()

        folders.requestDelete(work)
        try folders.confirmDelete()

        XCTAssertNil(folders.pendingDelete, "the sheet stayed up")
        XCTAssertEqual(try storedFolders().map(\.id), [family.id], "Work's row is still stored")
        XCTAssertEqual(try storedFolders().map(\.position), [0], "the positions were not compacted")
        XCTAssertEqual(try filed(under: work.id), [], "a chat is still filed under the deleted folder")
        XCTAssertEqual(try allChatIDs(), chatsBefore, "a chat left All")
        XCTAssertTrue(try Set((1 ... 6).map { "work-\($0)" }).isSubset(of: allChatIDs()))
        XCTAssertEqual(folders.toast, FolderStore.Toast(folderName: "Work", text: "Deleted \"Work\""))
    }

    func testTheToastCopyIsTheCallersSoMSGR416CanReuseTheDelete() throws {
        let folders = try requireFolders()
        let work = try folder("Work")

        try folders.delete(work, toastText: "Deleted \"Work\". Chats kept in All.")

        XCTAssertEqual(folders.toast?.text, "Deleted \"Work\". Chats kept in All.")
        XCTAssertEqual(folders.toast?.folderName, "Work")
        XCTAssertEqual(try filed(under: work.id), [])
    }

    func testConfirmWithoutAPendingFolderWritesNothing() throws {
        let folders = try requireFolders()
        let before = try storedFolders()

        try folders.confirmDelete()

        XCTAssertEqual(try storedFolders(), before)
        XCTAssertNil(folders.toast)
    }

    // MARK: - AC5: Undo inside the window

    func testUndoInsideTheWindowRestoresWorkFirstWithExactlyItsConversations() async throws {
        let folders = try requireFolders()
        let gate = try XCTUnwrap(gate)
        let work = try folder("Work")
        XCTAssertEqual(work.position, 0)

        folders.requestDelete(work)
        try folders.confirmDelete()
        await waitUntil("the 5 s undo window is open") { gate.requested.count == 1 }
        try folders.undo()

        XCTAssertNil(folders.toast, "Undo left the toast up")
        let restored = try storedFolders()
        XCTAssertEqual(restored.map(\.name), ["Work", "Family"], "Work did not return first")
        XCTAssertEqual(restored.first?.id, work.id)
        XCTAssertEqual(restored.first?.chatCount, 6)
        XCTAssertEqual(
            try filed(under: work.id),
            Set(Self.workIDs),
            "Undo did not re-file exactly the conversations Work held (the message request included)"
        )
        await waitUntil("Undo ended the window") { gate.cancelled == 1 }
    }

    // MARK: - AC6: the window runs out (pinned clock)

    func testWhenFiveSecondsPassTheDeletionStandsAndUndoGoes() async throws {
        let folders = try requireFolders()
        let gate = try XCTUnwrap(gate)
        let work = try folder("Work")

        try folders.delete(work)
        await waitUntil("the undo window is open") { gate.requested.count == 1 }
        XCTAssertEqual(gate.requested, [.seconds(5)], "the undo window is not 5 s")
        XCTAssertNotNil(folders.toast)

        gate.release()
        await waitUntil("the toast goes when the window runs out") { folders.toast == nil }

        XCTAssertEqual(gate.cancelled, 0, "the window was cancelled instead of running out")
        try folders.undo()
        XCTAssertEqual(try storedFolders().map(\.name), ["Family"], "a late Undo restored the folder")
        XCTAssertEqual(try filed(under: work.id), [])
    }

    func testUndoTwiceRestoresOnce() throws {
        let folders = try requireFolders()
        let work = try folder("Work")
        try folders.delete(work)

        try folders.undo()
        try folders.undo()

        XCTAssertEqual(try storedFolders().map(\.name), ["Work", "Family"])
    }

    func testASecondDeletionReplacesTheFirstToastAndWindow() async throws {
        let folders = try requireFolders()
        let gate = try XCTUnwrap(gate)
        let work = try folder("Work")
        let family = try folder("Family")

        try folders.delete(work)
        await waitUntil("Work's window is open") { gate.requested.count == 1 }
        try folders.delete(family)
        await waitUntil("Family's window replaced Work's") { gate.requested.count == 2 && gate.cancelled == 1 }
        XCTAssertEqual(folders.toast?.folderName, "Family")

        try folders.undo()

        XCTAssertEqual(try storedFolders().map(\.name), ["Family"], "Undo restored more than the latest deletion")
        XCTAssertEqual(try filed(under: work.id), [], "Work's deletion did not stand")
        XCTAssertEqual(try filed(under: family.id), ["family-1", "family-2", "family-3"])
    }

    func testARefusedRestoreThrowsAndLeavesTheDeletionStanding() throws {
        let folders = try requireFolders()
        let work = try folder("Work")
        try folders.delete(work)
        _ = try XCTUnwrap(store).createFolder(name: "Work")

        XCTAssertThrowsError(try folders.undo()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .folderNameTaken)
        }
        XCTAssertNil(folders.toast)
        XCTAssertEqual(try filed(under: work.id), [])
    }

    // MARK: - AC7: local only

    func testDeleteUndoAndExpiryMakeNoNetworkRequest() async throws {
        XCTAssertTrue(URLProtocol.registerClass(RecordingURLProtocol.self))
        defer { URLProtocol.unregisterClass(RecordingURLProtocol.self) }
        let folders = try requireFolders()
        let gate = try XCTUnwrap(gate)
        let work = try folder("Work")
        let family = try folder("Family")

        folders.requestDelete(work)
        folders.cancelDelete()
        folders.requestDelete(work)
        try folders.confirmDelete()
        try folders.undo()
        try folders.delete(family)
        await waitUntil("Family's window is open") { gate.requested.count == 2 }
        gate.release()
        await waitUntil("the window ran out") { folders.toast == nil }

        XCTAssertEqual(try storedFolders().map(\.name), ["Work"])
        XCTAssertEqual(
            RecordingURLProtocol.requests.compactMap { $0.url?.absoluteString },
            [],
            "a folder delete or undo reached for the network"
        )
    }
}
