import MsgrDesign
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-23.14-IOS: every visual value of the composer resolves to StoryCompose.dc.html's inline values through
/// MsgrDesign tokens. The canvas colour of a selected background is the token for its wire id (pixels are not
/// UI-testable and pixel diffing is out of policy, so the mapping is pinned here).
final class StoryComposerStyleTests: XCTestCase {
    private typealias Metric = MsgrStoryComposerMetric

    func testTheCanvasFillIsTheTokenForTheSelectedBackground() {
        for id in ["#3E6B14", "#1F5F8B", "#6B3FA0", "#B4532A", "#1C2226", "#A8325E"] {
            XCTAssertEqual(StoryComposerStyle.canvasFill(id), MsgrColor.storyBackgrounds[id], id)
        }
        XCTAssertNotEqual(StoryComposerStyle.canvasFill("#1F5F8B"), StoryComposerStyle.canvasFill("#3E6B14"))
    }

    func testTheArtboardsColoursMapToExistingTokens() {
        XCTAssertEqual(StoryComposerStyle.surface, MsgrColor.surface)
        XCTAssertEqual(StoryComposerStyle.raised, MsgrColor.surface2)
        XCTAssertEqual(StoryComposerStyle.accent, MsgrColor.accent)
        XCTAssertEqual(StoryComposerStyle.accentFill, MsgrColor.accentFade, "Post / the radio dot are not the fade")
        XCTAssertEqual(StoryComposerStyle.onAccent, MsgrColor.onAccent)
        XCTAssertEqual(StoryComposerStyle.muted, MsgrColor.muted)
        XCTAssertEqual(StoryComposerStyle.line, MsgrColor.border)
        XCTAssertEqual(StoryComposerStyle.lineStrong, MsgrColor.timerInactiveRing)
        XCTAssertEqual(StoryComposerStyle.canvasText, MsgrColor.storyChrome)
        XCTAssertEqual(Metric.toolOpacity, 0.28, "the tools sit on rgba(0,0,0,.28)")
    }

    func testTheArtboardsInlineValues() {
        XCTAssertEqual(Metric.headerHeight, 48)
        XCTAssertEqual(Metric.cancelSize, 44)
        XCTAssertEqual(Metric.segmentedRadius, 14)
        XCTAssertEqual(Metric.segmentRadius, 11)
        XCTAssertEqual(Metric.segmentedPadding, 3)
        XCTAssertEqual(Metric.segmentTextSize, 14)
        XCTAssertEqual(Metric.canvasHeight, 440)
        XCTAssertEqual(Metric.canvasSideMargin, 16)
        XCTAssertEqual(Metric.canvasRadius, 24)
        XCTAssertEqual(Metric.canvasPadding, 28)
        XCTAssertEqual(Metric.bodySize, 32)
        XCTAssertEqual(Metric.bodyLineHeight, 1.15)
        XCTAssertEqual(Metric.toolSize, 40)
        XCTAssertEqual(Metric.toolRadius, 13)
        XCTAssertEqual(Metric.swatchSize, 32)
        XCTAssertEqual(Metric.swatchRadius, 12)
        XCTAssertEqual(Metric.swatchGap, 12)
        XCTAssertEqual(Metric.swatchRingGap, 3)
        XCTAssertEqual(Metric.swatchRingWidth, 2)
        XCTAssertEqual(Metric.cardRadius, 18)
        XCTAssertEqual(Metric.cardHeaderSize, 13)
        XCTAssertEqual(Metric.rowMinHeight, 48)
        XCTAssertEqual(Metric.separator, 1)
        XCTAssertEqual(Metric.rowTitleSize, 15)
        XCTAssertEqual(Metric.rowSubtitleSize, 12)
        XCTAssertEqual(Metric.footerTextSize, 12)
        XCTAssertEqual(Metric.postHeight, 48)
        XCTAssertEqual(Metric.postRadius, 16)
        XCTAssertEqual(Metric.postTextSize, 16)
    }

    func testEveryTargetIsAtLeastFortyFourPoints() {
        XCTAssertGreaterThanOrEqual(Metric.postHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(Metric.cancelSize, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(StoryComposerStyle.swatchHitSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(StoryComposerStyle.swatchRingOutset, 5, "a 3 pt gap plus a 2 pt ring")
        // MSGR-11.174-IOS: Font style and Add link draw at 40 pt (below the minimum on their own) inside a 44 pt frame.
        XCTAssertLessThan(Metric.toolSize, MsgrMetric.minHitTarget, "the tools' visual alone is not a 44 pt target")
        XCTAssertGreaterThanOrEqual(StoryComposerStyle.toolHitSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(StoryComposerStyle.toolHitSize, 44)
    }

    /// MSGR-11.174-IOS: the 44 pt hit frames keep the 40 pt tools where the artboard draws them — 12 pt in from the
    /// canvas corner and 6 pt apart.
    func testTheToolHitFramesKeepTheArtboardsPlacement() {
        let overhang = (StoryComposerStyle.toolHitSize - Metric.toolSize) / 2
        XCTAssertEqual(StoryComposerStyle.toolHitInset + overhang, Metric.toolInset)
        XCTAssertEqual(StoryComposerStyle.toolHitGap + 2 * overhang, Metric.toolGap)
        XCTAssertEqual(StoryComposerStyle.toolHitInset, 10)
        XCTAssertEqual(StoryComposerStyle.toolHitGap, 2)
    }

    /// MSGR-23.9-IOS: each of the three segments reaches 44 pt (14 pt text + 2 × 8 pt padding + 2 × 3 pt pill padding
    /// + 2 × the outset) while the pill keeps the artboard's size; the selected one is raised, the others muted.
    func testTheSegmentsAreFortyFourPointsAndOnlyTheSelectedOneIsRaised() {
        let segment = Metric.segmentTextSize + 2 * Metric.segmentVerticalPadding
            + 2 * (Metric.segmentedPadding + StoryComposerStyle.segmentHitOutset)
        XCTAssertGreaterThanOrEqual(segment, MsgrMetric.minHitTarget)
        XCTAssertEqual(StoryComposerStyle.segmentHitOutset, 4)
        XCTAssertEqual(StoryComposerStyle.segmentFill(selected: true), MsgrColor.surface2)
        XCTAssertEqual(StoryComposerStyle.segmentFill(selected: false), Color.clear)
        XCTAssertEqual(StoryComposerStyle.segmentForeground(selected: true), MsgrColor.text)
        XCTAssertEqual(StoryComposerStyle.segmentForeground(selected: false), MsgrColor.muted)
        XCTAssertEqual(StoryComposerStyle.mediaCanvasFill, MsgrColor.storyStage)
        XCTAssertEqual(Metric.captionRadius, Metric.toolRadius)
    }

    func testTheCanvasFontFollowsTheStoryFontVocabulary() {
        XCTAssertEqual(StoryViewerStyle.storyFontName("display"), MsgrFont.displayBold)
        XCTAssertEqual(StoryViewerStyle.storyFontName("body"), MsgrFont.bodySemiBold)
        XCTAssertEqual(StoryViewerStyle.storyFontName("mono"), MsgrFont.monoMedium)
        XCTAssertEqual(StoryComposerStyle.canvasLineSpacing, 32 * 0.15, accuracy: 0.0001)
    }
}
