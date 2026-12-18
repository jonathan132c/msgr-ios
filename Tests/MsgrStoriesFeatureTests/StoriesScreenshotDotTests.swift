import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-33.7-IOS: a Stories row draws the warning dot only for a direct row whose author's stored flag is true — never
/// for a group row, even if the storage row claimed it.
final class StoriesScreenshotDotTests: XCTestCase {
    private static let now: Int64 = 1_767_312_000_000

    private func row(_ id: String, group: Bool, allowed: Bool) -> StoryListRow {
        StoryListRow(
            id: id,
            name: id,
            isGroup: group,
            tintIndex: 0,
            updates: [StoryUpdate(timestamp: Self.now - 1000, expiresAt: Self.now + 1000, viewed: false)],
            peerScreenshotsAllowed: allowed
        )
    }

    func testOnlyADirectFlaggedRowCarriesTheDot() {
        let sections = StoriesPresenter.sections(
            [
                row("direct-on", group: false, allowed: true),
                row("direct-off", group: false, allowed: false),
                row("group-on", group: true, allowed: true),
            ],
            now: Self.now
        )
        let flagged = sections.new.filter(\.screenshotsAllowed).map(\.id)
        XCTAssertEqual(flagged, ["direct-on"])
    }

    /// Review round 1: the row's Button ignores its children for VoiceOver, so the dot is announced only through the
    /// row's own label.
    func testOnlyAFlaggedRowsLabelCarriesAllowsScreenshots() {
        let sections = StoriesPresenter.sections(
            [
                row("direct-on", group: false, allowed: true),
                row("direct-off", group: false, allowed: false),
                row("group-on", group: true, allowed: true),
            ],
            now: Self.now
        )
        let labels = Dictionary(uniqueKeysWithValues: sections.new.map { ($0.id, $0.accessibilityLabel) })
        XCTAssertEqual(labels["direct-on"], "View direct-on’s story, 1 update · 0 min ago, Allows screenshots")
        XCTAssertEqual(labels["direct-off"], "View direct-off’s story, 1 update · 0 min ago")
        XCTAssertEqual(labels["group-on"], "View group-on’s story, Group story · 0 min ago")
    }
}
