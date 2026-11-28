import MsgrDesign
@testable import MsgrStoriesFeature
import XCTest

final class StoriesStyleTests: XCTestCase {
    func testArtboardGeometryTypographyAndRings() {
        XCTAssertEqual(StoriesStyle.titleSize, 32)
        XCTAssertEqual(StoriesStyle.buttonSize, 44)
        XCTAssertEqual(StoriesStyle.buttonRadius, 14)
        XCTAssertEqual(StoriesStyle.cardRadius, 18)
        XCTAssertEqual(StoriesStyle.avatarSize, 56)
        XCTAssertEqual(StoriesStyle.ringRadius, 20)
        XCTAssertEqual(StoriesStyle.avatarInset, 5)
        XCTAssertEqual(StoriesStyle.avatarRadius, 15)
        XCTAssertEqual(StoriesStyle.newRingWidth, 2.5)
        XCTAssertEqual(StoriesStyle.viewedRingWidth, 2)
        XCTAssertEqual(StoriesStyle.ownRingWidth, 2)
        XCTAssertGreaterThan(StoriesStyle.ownDash, 0)
        XCTAssertEqual(StoriesStyle.viewedOpacity, 0.8)
        XCTAssertEqual(StoriesStyle.badgeSize, 24)
        XCTAssertEqual(StoriesStyle.rowHeight, 72)
        XCTAssertEqual(StoriesStyle.rowGap, 14)
        XCTAssertEqual(StoriesStyle.nameSize, 16)
        XCTAssertEqual(StoriesStyle.captionSize, 13)
        XCTAssertEqual(StoriesStyle.sectionTracking, 0.6)
        XCTAssertEqual(StoriesStyle.accent, MsgrColor.accent)
        XCTAssertEqual(StoriesStyle.badgeFill, MsgrColor.accentFade, "the plus badge is not the accent fade")
        XCTAssertEqual(StoriesStyle.lineStrong, MsgrColor.timerInactiveRing)
        XCTAssertEqual(StoriesStyle.sectionTop, 14)
        XCTAssertEqual(StoriesStyle.sectionBottom, 6)
    }

    /// MSGR-23.17-IOS: the active own-story ring and preview reuse existing tokens — the New row's accent ring width,
    /// the avatar inset, the story backgrounds and the viewer's chrome / stage colours.
    func testActiveOwnStoryRingAndPreviewTokens() {
        XCTAssertEqual(StoriesStyle.activeRing, MsgrColor.accent)
        XCTAssertEqual(StoriesStyle.activeRingWidth, StoriesStyle.newRingWidth)
        XCTAssertEqual(StoriesStyle.activeRingWidth, 2.5)
        XCTAssertEqual(StoriesStyle.previewInset, StoriesStyle.avatarInset)
        XCTAssertEqual(StoriesStyle.previewText, MsgrColor.storyChrome)
        XCTAssertEqual(StoriesStyle.previewBackground("#1F5F8B"), MsgrColor.storyBackgrounds["#1F5F8B"])
        XCTAssertEqual(StoriesStyle.previewBackground(nil), MsgrColor.storyStage)
        XCTAssertEqual(StoriesStyle.previewBackground("#FFFFFF"), MsgrColor.storyStage)
        XCTAssertGreaterThanOrEqual(StoriesStyle.avatarSize, StoriesStyle.buttonSize, "the image is a ≥ 44 pt target")
    }
}
