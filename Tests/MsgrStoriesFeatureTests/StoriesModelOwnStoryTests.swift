import Foundation
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.17-IOS: the Stories model's own-story state over a real encrypted store — the card's active story is the
/// most recent unexpired own post, expiry (a clock signal, never a delete) drops it, the image tap opens the viewer on
/// the own row only, and own stories never become a New / Viewed row.
@MainActor
final class StoriesModelOwnStoryTests: XCTestCase {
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
        model = StoriesModel(
            makeStore: { StoryStore(database: database, now: { clock.value }) }, ownInitials: "RO", now: { clock.value }
        )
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

    private var store: StoryStore {
        get throws {
            let clock = clock
            return try StoryStore(database: XCTUnwrap(database), now: { clock.value })
        }
    }

    private func started() async throws -> StoriesModel {
        let model = try XCTUnwrap(model)
        await model.appear()
        await waitFor("initial story observation") { model.phase == .ready && model.rows.count == 5 }
        return model
    }

    private func post(_ body: String, at timestamp: Int64) throws {
        try store.recordOwnPost(
            NewOwnStory(kind: .text, body: body, background: "#1F5F8B", font: "display"), at: timestamp
        )
    }

    func testNoOwnStoriesYieldsInactiveCardState() async throws {
        let model = try await started()
        XCTAssertNil(model.ownStory)
        XCTAssertTrue(model.activeOwnStories.isEmpty)
        model.openOwnViewer()
        XCTAssertNil(model.viewer, "nothing to play without an active own story")
    }

    func testAPostBecomesTheCardsStoryAndTheNewestWins() async throws {
        let model = try await started()
        try post("First story", at: clock.value)
        await waitFor("first post observed") { model.ownStory?.body == "First story" }
        clock.advance(60000)
        try post("Second story", at: clock.value)
        await waitFor("second post observed") { model.ownStory?.body == "Second story" }
        XCTAssertEqual(model.activeOwnStories.map(\.body), ["First story", "Second story"])
    }

    /// Timer expiry, not deletion: the clock passing 24 h drops the card back to inactive even before any sweep, and an
    /// expired-only table reads the same as never having posted.
    func testExpiryByTheClockAloneRestoresTheInactiveState() async throws {
        let model = try await started()
        try post("Soon gone", at: clock.value)
        await waitFor("post observed") { model.ownStory != nil }

        clock.advance(StoryRules.lifetimeMilliseconds - 1)
        model.refreshTime()
        XCTAssertNotNil(model.ownStory, "still active one millisecond before 24 h")
        clock.advance(1)
        model.refreshTime()
        XCTAssertNil(model.ownStory, "expired at exactly 24 h with no database change")
        XCTAssertEqual(model.ownStories.count, 1, "the row is still stored; only the clock moved")

        await model.appear()
        await waitFor("the purge emptied the own table") { model.ownStories.isEmpty }
        XCTAssertNil(model.ownStory)
    }

    func testOpenOwnViewerPlaysOnlyTheOwnRowFromTheFirstStory() async throws {
        let model = try await started()
        try post("First story", at: clock.value)
        try post("Second story", at: clock.value + 1)
        clock.advance(1)
        await waitFor("posts observed") { model.activeOwnStories.count == 2 }

        model.openOwnViewer()
        let viewer = try XCTUnwrap(model.viewer)
        XCTAssertEqual(viewer.rows.map(\.id), [StoryStore.ownRowID])
        XCTAssertEqual(viewer.row?.name, "My story")
        XCTAssertEqual(viewer.row?.initials, "RO")
        XCTAssertTrue(viewer.isOwn)
        XCTAssertTrue(model.isViewerOnScreen)

        model.openOwnViewer()
        XCTAssertTrue(model.viewer === viewer, "a second tap is ignored")
        model.openComposer()
        XCTAssertNil(model.composer, "the composer never opens over the viewer")
    }

    /// The own story expiring while its viewer is up: closing the cover re-reads the clock, so the card drops the
    /// story with no sweep and no database change.
    func testClosingTheViewerAfterExpiryInvalidatesTheCard() async throws {
        let model = try await started()
        try post("Mine", at: clock.value)
        await waitFor("post observed") { model.ownStory != nil }
        model.openOwnViewer()
        let revision = model.revision
        clock.advance(StoryRules.lifetimeMilliseconds)
        model.closeViewer()
        model.viewerDidDisappear()
        XCTAssertGreaterThan(model.revision, revision, "the cover's dismissal must invalidate the card")
        XCTAssertNil(model.ownStory)
        XCTAssertFalse(model.isViewerOnScreen)
    }

    func testOpenComposerGuardsAgainstOpenViewer() async throws {
        let model = try await started()
        try post("Mine", at: clock.value)
        await waitFor("post observed") { model.ownStory != nil }
        model.openComposer()
        XCTAssertNotNil(model.composer)
        model.openOwnViewer()
        XCTAssertNil(model.viewer, "the viewer never opens over the composer")
    }

    func testOwnStoriesNeverAppearInSections() async throws {
        let model = try await started()
        try post("Mine", at: clock.value)
        await waitFor("post observed") { model.ownStory != nil }
        let sections = model.sections
        XCTAssertEqual((sections.new + sections.viewed).count, 5)
        XCTAssertFalse((sections.new + sections.viewed).contains { $0.id == StoryStore.ownRowID })
        XCTAssertFalse(model.rows.contains { $0.id == StoryStore.ownRowID })
    }

    func testStopDropsTheOwnStories() async throws {
        let model = try await started()
        try post("Mine", at: clock.value)
        await waitFor("post observed") { model.ownStory != nil }
        model.stop()
        XCTAssertNil(model.ownStory, "a cleared database must never flash the previous own story")
    }

    private func waitFor(_ name: String, _ condition: @escaping @MainActor () -> Bool) async {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let ready = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        ready.expectationDescription = name
        await fulfillment(of: [ready], timeout: 3)
    }
}
