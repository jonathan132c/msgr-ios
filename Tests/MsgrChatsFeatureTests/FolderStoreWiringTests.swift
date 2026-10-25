import Foundation
@testable import MsgrChatsFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-11.51-IOS: how `ChatListModel` wires its `FolderStore`, over a real encrypted database seeded with the Chat
/// folders artboard (Work 6, Family 3). The folder store reuses the store the list opened off the main actor (a
/// counting factory proves the first delete opens nothing more), and the undo window is injectable while production
/// keeps 5 s (`SleepGate` records the requested sleep; no wall time). Every wait is on an observed change, bounded.
@MainActor
final class FolderStoreWiringTests: XCTestCase {
    private var directory: URL?
    private var store: ConversationStore?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderStoreWiringTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let store = ConversationStore(database: database)
        try ChatListFixture.seedFolders(into: store, now: Date(timeIntervalSince1970: 1_800_000_000))
        self.store = store
    }

    override func tearDown() async throws {
        store = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func storedNames() throws -> [String] {
        try XCTUnwrap(store).snapshot(ChatListQuery()).folders.map(\.name)
    }

    /// A store factory that counts how often it runs.
    private func countingFactory(
        _ opens: LockedValue<Int>
    ) throws -> @Sendable () throws(MsgrStorageError) -> ConversationStore {
        let store = try XCTUnwrap(store)
        return { () throws(MsgrStorageError) -> ConversationStore in
            opens.update { $0 += 1 }
            return store
        }
    }

    private func started(_ model: ChatListModel) async throws -> ChatFolder {
        model.start()
        await waitUntil("the folders load") { model.phase == .ready && model.folders.count == 2 }
        return try XCTUnwrap(model.folders.first { $0.name == "Work" })
    }

    // MARK: - Nit 2: one store, opened off the main actor

    func testFolderDeleteReusesTheStoreTheModelOpened() async throws {
        let opens = LockedValue(0)
        let model = try ChatListModel(makeStore: countingFactory(opens), sleep: { _ in })
        defer { model.stop() }
        let work = try await started(model)
        XCTAssertEqual(opens.current, 1, "the list did not open its store exactly once")

        model.folderStore.requestDelete(work)
        try model.folderStore.confirmDelete()

        XCTAssertEqual(opens.current, 1, "the first delete opened a second store on the main actor")
        XCTAssertEqual(try storedNames(), ["Family"], "the delete was not written through the shared store")
    }

    func testAnAdoptedStoreIsUsedAndTheFactoryNeverRuns() throws {
        let opens = LockedValue(0)
        let folders = try FolderStore(makeStore: countingFactory(opens), sleep: { _ in })
        try folders.adopt(XCTUnwrap(store))
        let work = try XCTUnwrap(XCTUnwrap(store).snapshot(ChatListQuery()).folders.first { $0.name == "Work" })

        try folders.delete(work)
        try folders.undo()

        XCTAssertEqual(opens.current, 0, "the folder store opened its own store despite the adopted one")
        XCTAssertEqual(try storedNames(), ["Work", "Family"])
    }

    func testWithoutAnAdoptedStoreTheFactoryStillOpensOne() throws {
        let opens = LockedValue(0)
        let folders = try FolderStore(makeStore: countingFactory(opens), sleep: { _ in })
        let work = try XCTUnwrap(XCTUnwrap(store).snapshot(ChatListQuery()).folders.first { $0.name == "Work" })

        try folders.delete(work)

        XCTAssertEqual(opens.current, 1, "the lazy fallback did not open the store")
        XCTAssertEqual(try storedNames(), ["Family"])
    }

    // MARK: - Nit 1: the undo window is injectable, production keeps 5 s

    func testTheInjectedFolderUndoWindowReachesTheFolderStore() async throws {
        let store = try XCTUnwrap(store)
        let gate = SleepGate()
        let model = ChatListModel(makeStore: { store }, sleep: gate.sleeper, folderUndoWindow: .seconds(2))
        defer {
            gate.release()
            model.stop()
        }
        let work = try await started(model)

        try model.folderStore.delete(work)

        await waitUntil("the undo window is open") { gate.requested.count == 1 }
        XCTAssertEqual(gate.requested, [.seconds(2)], "the injected window did not reach the folder store")
    }

    func testWithoutAnInjectedWindowTheFolderStoreWaitsTheProductionFiveSeconds() async throws {
        let store = try XCTUnwrap(store)
        let gate = SleepGate()
        let model = ChatListModel(makeStore: { store }, sleep: gate.sleeper)
        defer {
            gate.release()
            model.stop()
        }
        let work = try await started(model)

        try model.folderStore.delete(work)

        await waitUntil("the undo window is open") { gate.requested.count == 1 }
        XCTAssertEqual(gate.requested, [FolderStore.undoWindow])
        XCTAssertEqual(FolderStore.undoWindow, .seconds(5))
    }
}
