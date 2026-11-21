import Foundation
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

@MainActor
final class StoriesModelTests: XCTestCase {
    private var root: URL?
    private var database: MsgrDatabase?
    private var model: StoriesModel?
    private let clock = StoriesTestClock(StoriesFixture.now)

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        try StoriesFixture.seed(into: database)
        let clock = clock
        model = StoriesModel(makeStore: { StoryStore(database: database, now: { clock.value }) }, now: { clock.value })
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        try database?.close()
        database = nil
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func started() async throws -> StoriesModel {
        let model = try XCTUnwrap(model)
        await model.appear()
        await waitFor("initial story observation") { model.phase == .ready && model.rows.count == 5 }
        return model
    }

    func testArtboardSectionsMetadataAndAccessibility() async throws {
        let model = try await started()
        XCTAssertEqual(model.sections.new.map(\.name), ["Mara Okafor", "Tenants Union", "Jonas Reyes"])
        XCTAssertEqual(model.sections.new.map(\.meta), [
            "3 updates · 2 h ago", "Group story · 4 h ago", "1 update · 7 h ago",
        ])
        XCTAssertEqual(model.sections.viewed.map(\.name), ["Dad", "Priya Lal"])
        XCTAssertEqual(model.sections.viewed.map(\.meta), ["1 update · 9 h ago", "2 updates · 20 h ago"])
        XCTAssertEqual(model.sections.new.first?.accessibilityLabel, "View Mara Okafor’s story, 3 updates · 2 h ago")
    }

    func testLoadingEndsOnlyAfterASuccessfulEmptySnapshot() async throws {
        let database = try XCTUnwrap(database)
        let pair = AsyncThrowingStream<[StoryListRow], any Error>.makeStream()
        let loadingModel = StoriesModel(makeStore: {
            StoryStore(database: database, now: { StoriesFixture.now })
        }, now: { StoriesFixture.now }, observe: { _ in pair.stream })
        defer {
            loadingModel.stop()
            pair.continuation.finish()
        }
        await loadingModel.appear()
        XCTAssertEqual(loadingModel.phase, .loading)
        XCTAssertTrue(loadingModel.rows.isEmpty)

        pair.continuation.yield([])
        await waitFor("successful empty snapshot finishes loading") { loadingModel.phase == .ready }
        XCTAssertTrue(loadingModel.sections.isEmpty)
    }

    func testFailedStoreOpenReportsFailure() async {
        let failedModel = StoriesModel(makeStore: { throw MsgrStorageError.readFailed })
        defer { failedModel.stop() }
        await failedModel.appear()
        XCTAssertEqual(failedModel.phase, .failed)
        XCTAssertTrue(failedModel.rows.isEmpty)
    }

    func testObservationFailureClearsStaleRowsAndRetryRestartsTheProductionObservation() async throws {
        let database = try XCTUnwrap(database)
        let pair = AsyncThrowingStream<[StoryListRow], any Error>.makeStream()
        var attempts = 0
        let recoveringModel = StoriesModel(makeStore: {
            StoryStore(database: database, now: { StoriesFixture.now })
        }, now: { StoriesFixture.now }, observe: { store in
            attempts += 1
            return attempts == 1 ? pair.stream : store.updates()
        })
        defer {
            recoveringModel.stop()
            pair.continuation.finish()
        }
        await recoveringModel.appear()
        try pair.continuation.yield(StoryStore(database: database, now: { StoriesFixture.now }).snapshot())
        await waitFor("initial rows rendered before the observation fails") {
            recoveringModel.phase == .ready && recoveringModel.rows.count == 5
        }

        pair.continuation.finish(throwing: MsgrStorageError.readFailed)
        await waitFor("observation failure replaces the snapshot") { recoveringModel.phase == .failed }
        XCTAssertTrue(recoveringModel.rows.isEmpty)
        XCTAssertTrue(recoveringModel.sections.isEmpty)

        await recoveringModel.appear()
        await waitFor("retry receives the real store snapshot") {
            recoveringModel.phase == .ready && recoveringModel.rows.count == 5
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(recoveringModel.sections.new.first?.name, "Mara Okafor")
    }

    func testExpiredIndividualStoryIsDeletedAndMaraRetainsTwoUpdates() async throws {
        let model = try await started()
        clock.advance(60001)
        await model.appear()
        await waitFor("expired Mara update removed from observation") {
            model.sections.new.first?.meta == "2 updates · 2 h ago"
        }
        let records = try StoryStore(database: XCTUnwrap(database)).records()
        XCTAssertEqual(records.filter { $0.authorAci == StoriesFixture.mara }.count, 2)
        XCTAssertFalse(records.contains { $0.content.timestamp == StoriesFixture.now - 86_340_000 })
    }

    func testLastStoryExpiryRemovesAuthorRow() async throws {
        let model = try await started()
        clock.advance(86_400_000)
        await model.appear()
        await waitFor("all authors disappear") { model.sections.isEmpty }
        XCTAssertTrue(try StoryStore(database: XCTUnwrap(database)).records().isEmpty)
    }

    func testBackgroundInsertUpdatesGroupingAndOrdering() async throws {
        let model = try await started()
        let database = try XCTUnwrap(database)
        let timestamp = clock.value
        _ = try await Task.detached {
            try StoryStore(database: database).receive(
                NewStory(
                    timestamp: timestamp,
                    body: "newest",
                    background: "#3E6B14",
                    font: "body"
                ),
                authorAci: StoriesFixture.mara,
                guid: UUID().uuidString,
                receivedAt: timestamp
            )
        }.value
        await waitFor("background receipt updates existing author") {
            model.sections.new.first?.meta == "4 updates · 0 min ago"
        }
        XCTAssertEqual(model.sections.new.count, 3)
    }

    func testStoppedObservationCannotReshowStoriesClearedWhileTheTabWasHidden() async throws {
        let model = try await started()
        model.stop()
        let preferences = try PreferencesStore(database: XCTUnwrap(database))
        var off = PrivacyPreferences.defaults
        off.stories = false
        try preferences.write(off)
        try preferences.write(.defaults)

        XCTAssertTrue(model.sections.isEmpty, "the returning tab must not render its old snapshot before observing")
        XCTAssertEqual(model.phase, .loading)
        await model.appear()
        await waitFor("restarted observation confirms the cleared store") {
            model.phase == .ready && model.rows.isEmpty
        }
        XCTAssertTrue(model.sections.isEmpty)
    }

    /// MSGR-11.173-IOS: on iOS the viewer's cover fires the list's onDisappear (which keeps observing while a viewer
    /// is set) and, once it closes, the list's `.task` runs `appear()` again. That return must reuse the observation
    /// kept under the cover — no restart, no `.loading` flash, no cleared rows — while still purging expired stories.
    func testClosingTheViewerKeepsTheListsObservationAndStillPurges() async throws {
        let database = try XCTUnwrap(database)
        let clock = clock
        var observations = 0
        let model = StoriesModel(makeStore: {
            StoryStore(database: database, now: { clock.value })
        }, now: { clock.value }, observe: { store in
            observations += 1
            return store.updates()
        })
        defer { model.stop() }
        await model.appear()
        await waitFor("initial story observation") { model.phase == .ready && model.rows.count == 5 }

        let row = try XCTUnwrap(model.sections.new.first)
        model.openViewer(rowID: row.id)
        try XCTUnwrap(model.viewer).dismiss()
        model.viewerDidDisappear()
        clock.advance(60001)
        await model.appear()

        XCTAssertEqual(observations, 1, "the observation kept under the cover is reused, not restarted")
        XCTAssertEqual(model.phase, .ready, "closing the viewer never drops the list back to loading")
        XCTAssertEqual(model.rows.count, 5)
        await waitFor("the return still purged the expired Mara update") {
            model.sections.new.first?.meta == "2 updates · 2 h ago"
        }
        XCTAssertEqual(observations, 1)
    }

    func testStopDuringOpenCancelsWithoutApplyingTheSnapshot() async throws {
        let database = try XCTUnwrap(database)
        let entered = expectation(description: "store factory entered off the main actor")
        let gate = DispatchSemaphore(value: 0)
        let openingModel = StoriesModel(makeStore: {
            XCTAssertFalse(Thread.isMainThread)
            entered.fulfill()
            guard gate.wait(timeout: .now() + 5) == .success else { throw MsgrStorageError.readFailed }
            return StoryStore(database: database)
        })
        let appearing = Task { await openingModel.appear() }
        await fulfillment(of: [entered], timeout: 3)
        openingModel.stop()
        gate.signal()
        await appearing.value
        XCTAssertEqual(openingModel.phase, .loading)
        XCTAssertTrue(openingModel.rows.isEmpty)
    }

    func testGroupAggregatesMultipleAuthorsAndTitleChangesStayLive() async throws {
        let model = try await started()
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        var group = try XCTUnwrap(groups.group(id: StoriesFixture.group))
        let author = UUID().uuidString.lowercased()
        group.members.append(GroupMember(aci: author, role: .member))
        group.name = "Renamed Union"
        _ = try groups.save(group)
        _ = try StoryStore(database: database).receive(NewStory(
            timestamp: clock.value, groupId: StoriesFixture.group, body: "another author",
            background: "#3E6B14", font: "body"
        ), authorAci: author, guid: UUID().uuidString, receivedAt: clock.value)
        await waitFor("group receipt aggregated under its live title and moved to newest") {
            model.sections.new.first?.name == "Renamed Union"
                && model.sections.new.first?.meta == "Group story · 0 min ago"
                && model.rows.first { $0.isGroup }?.updates.count == 2
        }
        XCTAssertEqual(model.sections.new.first?.meta, "Group story · 0 min ago")
        XCTAssertEqual(model.rows.first { $0.isGroup }?.updates.count, 2)
        XCTAssertEqual(model.rows.filter(\.isGroup).count, 1)
    }

    private func waitFor(_ name: String, _ condition: @escaping @MainActor () -> Bool) async {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let ready = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        ready.expectationDescription = name
        await fulfillment(of: [ready], timeout: 3)
    }
}

final class StoriesTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(_ current: Int64) {
        self.current = current
    }

    var value: Int64 {
        lock.withLock { current }
    }

    func advance(_ delta: Int64) {
        lock.withLock { current += delta }
    }
}
