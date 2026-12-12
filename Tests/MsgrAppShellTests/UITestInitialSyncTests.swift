#if DEBUG
    import Foundation
    import GRDB
    @testable import MsgrAppShell
    import MsgrProtocol
    import MsgrSecurity
    @testable import MsgrStorage
    import XCTest

    /// MSGR-32.13-IOS: the DEBUG-only in-process phone behind `-msgr-ui-test-initial-sync` is the published vector and
    /// really drives the PRODUCTION importer, so the focused UI run exercises the same path the app ships.
    final class UITestInitialSyncTests: XCTestCase {
        private func fixture() throws -> [String: Any] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/linked-initial-state-vector.json")
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        }

        /// A throwaway encrypted database, removed when the test ends.
        private func openDatabase() throws -> MsgrDatabase {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("UITestInitialSync-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
            return try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
        }

        func testTheCompiledInBytesAreThePublishedVectorsSnapshot() throws {
            let fixture = try fixture()
            XCTAssertEqual(UITestInitialSync.vector, try Data(XCTUnwrap(fixture["snapshot"] as? String).utf8))
            XCTAssertEqual(UITestInitialSync.snapshotId, fixture["snapshotId"] as? String)
            XCTAssertEqual(UITestInitialSync.timestamp, (fixture["timestamp"] as? NSNumber)?.int64Value)
        }

        func testTheModeIsReadFromItsArgumentOnly() {
            XCTAssertNil(UITestInitialSync.mode(["-msgr-ui-test-keychain", "registered"]))
            XCTAssertEqual(UITestInitialSync.mode([UITestInitialSync.argument, "hold"]), .hold)
            XCTAssertEqual(UITestInitialSync.mode([UITestInitialSync.argument, "complete"]), .complete)
            XCTAssertNil(UITestInitialSync.mode([UITestInitialSync.argument, "other"]))
            XCTAssertEqual(UITestInitialSync.deviceId([UITestInitialSync.argument, "hold"]), 2)
            XCTAssertEqual(UITestInitialSync.deviceId(["-msgr-ui-test-keychain", "registered"]), 1, "stays primary")
        }

        func testTheDeliveryOrderIsShuffledWithOneDuplicateAndSpansTheWholeVector() {
            let order = UITestInitialSync.deliveryOrder()
            XCTAssertEqual(order.map(\.index), [2, 0, 2, 1])
            XCTAssertTrue(order.allSatisfy { $0.total == 3 && $0.snapshotId == UITestInitialSync.snapshotId })
            let byIndex = Dictionary(order.map { ($0.index, $0.data) }, uniquingKeysWith: { first, _ in first })
            let joined = (0 ..< 3).reduce(into: Data()) { $0 += byIndex[$1] ?? Data() }
            XCTAssertEqual(joined, UITestInitialSync.vector)
        }

        func testHoldWithholdsTheLastChunkUntilReleasedThenTheProductionImporterCompletes() async throws {
            let database = try openDatabase()
            let progress = InitialStateProgressFeed()
            let store = LinkedStateImportStore(database: database)
            let stub = UITestInitialSync.Stub(
                importer: LinkedStateImporter(store: store, progress: progress), holdsLast: true
            )

            await stub.request()
            XCTAssertFalse(try store.isInitialSyncComplete(), "the held chunk was delivered with the request")
            XCTAssertEqual(progress.latest, .receiving(received: 2, total: 3))

            await stub.release()
            XCTAssertTrue(try store.isInitialSyncComplete())
            XCTAssertEqual(progress.latest, .completed)
            let rows = try await database.queue.read { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM conversations WHERE id IN ('conv-alice', 'conv-group')")
            }
            XCTAssertEqual(rows, 2)
        }

        func testCompleteModeDeliversEverythingWithTheRequest() async throws {
            let database = try openDatabase()
            let store = LinkedStateImportStore(database: database)
            let stub = UITestInitialSync.Stub(
                importer: LinkedStateImporter(store: store, progress: InitialStateProgressFeed()), holdsLast: false
            )

            await stub.request()

            XCTAssertTrue(try store.isInitialSyncComplete())
        }
    }
#endif
