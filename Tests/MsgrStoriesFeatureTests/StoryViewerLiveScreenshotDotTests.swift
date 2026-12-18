import Foundation
import MsgrSecurity
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-11.277-IOS: the open story viewer's header dot follows the poster's STORED "allows screenshots" flag. The
/// header used to copy the flag once, when the viewer opened, so a fetch that landed while it was up never showed. Here
/// a real store write travels the real list observation into the open viewer (never reopened), and the row order the
/// viewer snapshotted at open does not move.
@MainActor
final class StoryViewerLiveScreenshotDotTests: XCTestCase {
    private static let key = Data(repeating: 0x5D, count: PeerProfileStore.keyLength)

    private var root: URL?
    private var database: MsgrDatabase?
    private var model: StoriesModel?
    private let clock = StoriesTestClock(StoriesFixture.now)

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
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

    /// A completed profile fetch for Mara storing `allowed`, as `ProfileRefresher` records one.
    private func recordFlag(_ allowed: Bool) throws {
        let database = try XCTUnwrap(database)
        let peers = PeerProfileStore(database: database)
        try peers.learnProfileKey(aci: StoriesFixture.mara, key: Self.key)
        let profile = FetchedProfile(name: nil, about: nil, avatar: nil, screenshotsAllowed: allowed)
        XCTAssertTrue(try peers.recordFetch(aci: StoriesFixture.mara, key: Self.key, profile: profile, now: 1))
    }

    func testTheOpenViewersHeaderFollowsTheStoredFlagWithoutReopening() async throws {
        let model = try await started()
        let mara = try XCTUnwrap(model.sections.new.first { $0.name == "Mara Okafor" })
        model.openViewer(rowID: mara.id)
        let viewer = try XCTUnwrap(model.viewer)
        let order = viewer.rows.map(\.id)
        XCTAssertEqual(viewer.row?.id, mara.id)
        XCTAssertEqual(viewer.row?.screenshotsAllowed, false)

        try recordFlag(true)
        await waitFor("the open viewer's header flag turns on") { viewer.row?.screenshotsAllowed == true }
        XCTAssertTrue(model.viewer === viewer, "the flag flipped on the same viewer, not a reopened one")

        try recordFlag(false)
        await waitFor("the open viewer's header flag turns off") { viewer.row?.screenshotsAllowed == false }

        XCTAssertEqual(viewer.rows.map(\.id), order, "the open-time order is a snapshot: nothing reordered")
        XCTAssertEqual(viewer.row?.id, mara.id)
    }

    func testAGroupRowStaysUnflaggedWhileADirectRowFlips() async throws {
        let model = try await started()
        let group = try XCTUnwrap(model.sections.new.first { $0.name == StoriesFixture.groupName })
        model.openViewer(rowID: group.id)
        let viewer = try XCTUnwrap(model.viewer)

        try recordFlag(true)
        // The flag landed in the list (Mara's row) before anything is asserted about the group's header.
        await waitFor("the list shows Mara's flag") {
            model.sections.new.first { $0.name == "Mara Okafor" }?.screenshotsAllowed == true
        }
        await waitFor("the flag reached the viewer's live overlay") {
            viewer.liveScreenshotsAllowed.values.contains(true)
        }
        XCTAssertEqual(viewer.row?.id, group.id)
        XCTAssertEqual(viewer.row?.screenshotsAllowed, false)
    }

    func testApplyingFlagsIgnoresUnknownRowsAndNeverFlagsTheOwnRow() {
        let own = StoryViewerModel.Row(id: StoryStore.ownRowID, name: "My story", initials: "ME", tintIndex: 0)
        let viewer = StoryViewerModel(
            rows: [own], startRow: 0, makeStore: { throw MsgrStorageError.couldNotOpenDatabase }, now: { 0 }
        )
        viewer.applyScreenshotFlags([StoryStore.ownRowID: true, "someone-else": true])
        XCTAssertEqual(viewer.row?.screenshotsAllowed, false, "the own row is never flagged")
        XCTAssertTrue(viewer.liveScreenshotsAllowed.isEmpty, "an id the viewer does not hold is ignored")

        let direct = StoryViewerModel.Row(id: "direct", name: "Direct", initials: "DI", tintIndex: 0)
        let two = StoryViewerModel(
            rows: [own, direct], startRow: 1, makeStore: { throw MsgrStorageError.couldNotOpenDatabase }, now: { 0 }
        )
        two.applyScreenshotFlags(["direct": true])
        XCTAssertEqual(two.row?.screenshotsAllowed, true)
        XCTAssertEqual(two.rows.map(\.screenshotsAllowed), [false, false], "the open-time snapshot itself is untouched")
    }

    private func waitFor(_ name: String, _ condition: @escaping @MainActor () -> Bool) async {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let ready = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        ready.expectationDescription = name
        await fulfillment(of: [ready], timeout: 3)
    }
}
