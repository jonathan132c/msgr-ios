import MsgrDesign
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-11.173-IOS: the story viewer's Dynamic Type caps. `swift test` runs on macOS, where `UIFontMetrics` never
/// scales, so these pin the caps the fonts are built with and the geometry they guarantee, not a measured render.
final class StoryViewerStyleTests: XCTestCase {
    /// The 1.25 line height the header's caps are sized against.
    private let lineHeight: CGFloat = 1.25

    func testTheHeaderNameAndSubtitleAreCappedToFitTheFixedHeader() {
        XCTAssertEqual(StoryViewerStyle.headerHeight, 48)
        XCTAssertEqual(StoryViewerStyle.nameMaxSize, MsgrStoryViewerMetric.nameMaxSize)
        XCTAssertEqual(StoryViewerStyle.subtitleMaxSize, MsgrStoryViewerMetric.subtitleMaxSize)
        XCTAssertEqual(StoryViewerStyle.nameMaxSize, 20)
        XCTAssertEqual(StoryViewerStyle.subtitleMaxSize, 16)
        XCTAssertGreaterThanOrEqual(StoryViewerStyle.nameMaxSize, MsgrStoryViewerMetric.nameSize)
        XCTAssertGreaterThanOrEqual(StoryViewerStyle.subtitleMaxSize, MsgrStoryViewerMetric.subtitleSize)
        XCTAssertLessThanOrEqual(
            (StoryViewerStyle.nameMaxSize + StoryViewerStyle.subtitleMaxSize) * lineHeight,
            StoryViewerStyle.headerHeight,
            "both header lines at their largest size fit inside the 48 pt header"
        )
    }

    func testTheTextStoryBodyIsCappedAndShrinksInsteadOfClipping() {
        XCTAssertEqual(StoryViewerStyle.displayMaxSize, MsgrStoryViewerMetric.displayMaxSize)
        XCTAssertEqual(StoryViewerStyle.displayMaxSize, 44)
        XCTAssertGreaterThan(StoryViewerStyle.displayMaxSize, MsgrStoryViewerMetric.displaySize)
        XCTAssertEqual(StoryViewerStyle.displayMinimumScale, 0.5)
        XCTAssertGreaterThan(StoryViewerStyle.displayMinimumScale, 0)
        XCTAssertLessThan(StoryViewerStyle.displayMinimumScale, 1)
    }
}
