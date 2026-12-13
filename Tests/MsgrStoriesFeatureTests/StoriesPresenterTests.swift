import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

final class StoriesPresenterTests: XCTestCase {
    func testMixedViewedGroupAndDeterministicEqualTimestampOrdering() {
        let rows = [
            row("b", group: true, updates: [update(100, viewed: true), update(90)]),
            row("a", updates: [update(100)]),
            row("c", updates: [update(110, viewed: true)]),
        ]
        let sections = StoriesPresenter.sections(rows, now: 200)
        XCTAssertEqual(sections.new.map(\.id), ["a", "b"])
        XCTAssertEqual(sections.viewed.map(\.id), ["c"])
        XCTAssertEqual(sections.new.last?.meta, "Group story · 0 min ago")
        XCTAssertEqual(sections.new.first?.accessibilityLabel, "View a’s story, 1 update · 0 min ago")
    }

    func testIndividualExpiryChangesCountAndViewedSectionBeforeDeletingLastRow() {
        let rows = [row("Mara Okafor", updates: [
            StoryUpdate(timestamp: 1, expiresAt: 100, viewed: false),
            StoryUpdate(timestamp: 2, expiresAt: 200, viewed: true),
        ])]
        XCTAssertEqual(StoriesPresenter.sections(rows, now: 99).new.first?.meta, "2 updates · 0 min ago")
        XCTAssertEqual(StoriesPresenter.sections(rows, now: 100).viewed.first?.meta, "1 update · 0 min ago")
        XCTAssertTrue(StoriesPresenter.sections(rows, now: 200).isEmpty)
    }

    func testMinuteHourBoundaryAndFutureTimestamp() {
        XCTAssertEqual(StoriesPresenter.age(timestamp: 0, now: 3_599_999), "59 min ago")
        XCTAssertEqual(StoriesPresenter.age(timestamp: 0, now: 3_600_000), "1 h ago")
        XCTAssertEqual(StoriesPresenter.age(timestamp: 1, now: 0), "0 min ago")
    }

    /// MSGR-33.7-IOS: a direct author's flag reaches the row (and its one VoiceOver label); a group row never carries
    /// one, even if a stored row claimed it.
    func testTheScreenshotFlagReachesDirectRowsOnly() {
        let rows = [
            row("a", updates: [update(100)], allowsScreenshots: true),
            row("b", group: true, updates: [update(90)], allowsScreenshots: true),
            row("c", updates: [update(80)]),
        ]
        let new = StoriesPresenter.sections(rows, now: 200).new
        XCTAssertEqual(new.map(\.allowsScreenshots), [true, false, false])
        XCTAssertEqual(new.first?.accessibilityLabel, "View a’s story, 1 update · 0 min ago, Allows screenshots")
        XCTAssertEqual(new.last?.accessibilityLabel, "View c’s story, 1 update · 0 min ago")
    }

    private func update(_ timestamp: Int64, viewed: Bool = false) -> StoryUpdate {
        StoryUpdate(timestamp: timestamp, expiresAt: 1000, viewed: viewed)
    }

    private func row(
        _ id: String,
        group: Bool = false,
        updates: [StoryUpdate],
        allowsScreenshots: Bool = false
    ) -> StoryListRow {
        StoryListRow(
            id: id, name: id, isGroup: group, tintIndex: 0, updates: updates, allowsScreenshots: allowsScreenshots
        )
    }
}
