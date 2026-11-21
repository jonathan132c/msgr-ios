import AppKit
import MsgrCore
import MsgrDesign
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// The sensitive screen the hosted viewer published, signalled to the test as it arrives.
private final class PublishedViewerScreen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SensitiveScreen?
    let arrived = XCTestExpectation(description: "the viewer published its sensitive-screen registration")

    var screen: SensitiveScreen? {
        lock.withLock { value }
    }

    func record(_ screen: SensitiveScreen?) {
        guard let screen else { return }
        let first = lock.withLock {
            defer { value = screen }
            return value == nil
        }
        if first {
            arrived.fulfill()
        }
    }
}

/// MSGR-23.12-IOS: the viewer hosted in an AppKit window at the artboard's 390 x 844 — always dark (a black stage
/// below the reply-bar line and white chrome) in BOTH colour schemes, and registered as the sensitive `.storyViewer`
/// screen while it is up. The simulator suites drive it end to end.
@MainActor
final class StoryViewerRenderTests: XCTestCase {
    private static let size = CGSize(width: 390, height: 844)
    private var rig: StoryViewerRig?

    override func setUp() async throws {
        rig = try StoryViewerRig()
    }

    override func tearDown() async throws {
        rig?.close()
        rig = nil
    }

    func testTheViewerRegistersAsTheSensitiveStoryViewerScreen() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Mara Okafor")
        let published = PublishedViewerScreen()
        _ = try draw(model, scheme: .light, published: published)
        await fulfillment(of: [published.arrived], timeout: 3)
        XCTAssertEqual(published.screen, .storyViewer)
    }

    func testTheStageIsBlackAndTheChromeWhiteInBothColourSchemes() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Mara Okafor")
        for scheme in [ColorScheme.light, .dark] {
            let bitmap = try draw(model, scheme: scheme, published: nil)
            let gap = try color(in: bitmap, x: 195, y: Self.size.height - MsgrStoryViewerMetric.replyBarGap / 2)
            XCTAssertLessThan(gap.brightnessComponent, 0.05, "\(scheme): the stage outside the story is not black")
            let watched = try color(in: bitmap, x: 40, y: MsgrStoryViewerMetric.barsTop + 1.5)
            XCTAssertGreaterThan(watched.brightnessComponent, 0.9, "\(scheme): the watched bar is not white")
            XCTAssertLessThan(watched.saturationComponent, 0.1, "\(scheme): the watched bar is not white")
            // The text story fills the stage with its own background (#3E6B14, a moss green), never the scheme's.
            let story = try color(in: bitmap, x: 4, y: 300)
            XCTAssertGreaterThan(story.greenComponent, story.redComponent, "\(scheme): story background")
            XCTAssertGreaterThan(story.greenComponent, story.blueComponent, "\(scheme): story background")
            XCTAssertGreaterThan(story.brightnessComponent, 0.2, "\(scheme): story background")
        }
    }

    /// MSGR-23.6-IOS: the reply bar in the reserved area — the third React button's 12 % white disc 12 pt from the
    /// right and 30 pt from the bottom, the black stage between the field and the buttons.
    func testTheReplyBarDrawsItsReactButtonsInTheReservedArea() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Mara Okafor")
        let bitmap = try draw(model, scheme: .dark, published: nil)
        let size = MsgrStoryViewerMetric.reactButtonSize
        let centerX = Self.size.width - MsgrStoryViewerMetric.replyBarInset - size / 2
        let centerY = Self.size.height - MsgrStoryViewerMetric.replyBarBottom - size / 2
        // Inside the disc, clear of its 20 pt emoji.
        let disc = try color(in: bitmap, x: centerX, y: centerY - 17)
        XCTAssertGreaterThan(disc.brightnessComponent, 0.06, "the React button's fill is missing")
        XCTAssertLessThan(disc.brightnessComponent, 0.25, "the React button's fill is not 12 % white")
        let gap = try color(in: bitmap, x: centerX, y: centerY - size / 2 - 6)
        XCTAssertLessThan(gap.brightnessComponent, 0.05, "above the bar the stage stays black")
    }

    func testTheReplyBarMapsTheArtboardsValues() {
        XCTAssertEqual(StoryViewerStyle.replyBarInset, 12)
        XCTAssertEqual(StoryViewerStyle.replyBarBottom, 30)
        XCTAssertEqual(StoryViewerStyle.replyBarSpacing, 8)
        XCTAssertEqual(StoryViewerStyle.replyFieldHeight, 48)
        XCTAssertEqual(StoryViewerStyle.replyFieldRadius, 24)
        XCTAssertEqual(StoryViewerStyle.replyFieldBorder, 1)
        XCTAssertEqual(StoryViewerStyle.replyFieldPadding, 18)
        XCTAssertEqual(StoryViewerStyle.replyFieldStroke, MsgrColor.storyChrome.opacity(0.35))
        XCTAssertEqual(StoryViewerStyle.replyPlaceholder, MsgrColor.storyChrome.opacity(0.7))
        XCTAssertEqual(StoryViewerStyle.reactButtonSize, 44)
        XCTAssertEqual(StoryViewerStyle.reactButtonRadius, 22)
        XCTAssertEqual(StoryViewerStyle.reactButtonFill, MsgrColor.storyChrome.opacity(0.12))
        XCTAssertEqual(MsgrStoryViewerMetric.replyTextSize, 15)
        XCTAssertLessThan(
            MsgrStoryViewerMetric.replyTextMaxSize * 1.5, MsgrStoryViewerMetric.replyFieldHeight,
            "the capped reply text's line fits the fixed 48 pt capsule"
        )
        XCTAssertEqual(MsgrStoryViewerMetric.reactEmojiSize, 20)
    }

    func testOneBarPerStoryFourPointsApartAcrossTheInsetWidth() {
        let bars = StoryProgressBars.bars(count: 3, width: 366)
        XCTAssertEqual(bars.count, 3)
        for (bar, minX) in zip(bars, [0, 123.3333, 246.6667] as [CGFloat]) {
            XCTAssertEqual(bar.minX, minX, accuracy: 0.001)
        }
        XCTAssertEqual(bars[0].width, (366 - 8) / 3, accuracy: 0.0001)
        XCTAssertTrue(StoryProgressBars.bars(count: 0, width: 366).isEmpty)
    }

    func testStyleMapsEveryValueToTheArtboardsTokens() {
        XCTAssertEqual(StoryViewerStyle.stage, MsgrColor.storyStage)
        XCTAssertEqual(StoryViewerStyle.chrome, MsgrColor.storyChrome)
        XCTAssertEqual(StoryViewerStyle.barHeight, 3)
        XCTAssertEqual(StoryViewerStyle.barGap, 4)
        XCTAssertEqual(StoryViewerStyle.barInset, 12)
        XCTAssertEqual(StoryViewerStyle.avatarSize, 36)
        XCTAssertEqual(StoryViewerStyle.avatarRadius, 13)
        XCTAssertEqual(StoryViewerStyle.buttonSize, 44)
        XCTAssertEqual(StoryViewerStyle.replyBarGap, 96)
        XCTAssertEqual(StoryViewerStyle.stageBottomRadius, 24)
        XCTAssertEqual(MsgrStoryViewerMetric.nameSize, 15)
        XCTAssertEqual(MsgrStoryViewerMetric.subtitleSize, 12)
        XCTAssertEqual(MsgrStoryViewerMetric.subtitleOpacity, 0.75)
        XCTAssertEqual(MsgrStoryViewerMetric.displaySize, 34)
        XCTAssertEqual(MsgrStoryViewerMetric.displayLineHeight, 1.12)
        XCTAssertEqual(MsgrStoryViewerMetric.displayTracking, -0.4)
        XCTAssertEqual(MsgrStoryViewerMetric.captionSize, 14)
        XCTAssertEqual(MsgrStoryViewerMetric.captionOpacity, 0.7)
        XCTAssertEqual(MsgrStoryViewerMetric.watchedOpacity, 0.95)
        XCTAssertEqual(MsgrStoryViewerMetric.upcomingOpacity, 0.3)
        XCTAssertEqual(MsgrStoryViewerMetric.storyMilliseconds, 5000)
        XCTAssertEqual(StoryViewerStyle.storyFontName("display"), MsgrFont.displayBold)
        XCTAssertEqual(StoryViewerStyle.storyFontName("body"), MsgrFont.bodySemiBold)
        XCTAssertEqual(StoryViewerStyle.storyFontName("mono"), MsgrFont.monoMedium)
        XCTAssertEqual(StoryViewerStyle.background("#1F5F8B"), MsgrColor.storyBackgrounds["#1F5F8B"])
        XCTAssertEqual(StoryViewerStyle.background("#FFFFFF"), MsgrColor.storyStage)
        XCTAssertEqual(Set(MsgrColor.storyBackgrounds.keys), StoryRules.backgrounds)
    }

    private func draw(
        _ model: StoryViewerModel, scheme: ColorScheme, published: PublishedViewerScreen?
    ) throws -> NSBitmapImageRep {
        let host = NSHostingView(
            rootView: StoryViewerView(model: model)
                .environment(\.colorScheme, scheme)
                .environment(\.msgrBlockScreenshots, false)
                .onPreferenceChange(MsgrSensitiveScreenKey.self) { screen in published?.record(screen) }
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the viewer did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size, Self.size)
        return bitmap
    }

    /// The colour at point (`x`, `y`) from the top-left corner.
    private func color(in bitmap: NSBitmapImageRep, x: CGFloat, y: CGFloat) throws -> NSColor {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let raw = try XCTUnwrap(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale)))
        return try XCTUnwrap(raw.usingColorSpace(.sRGB))
    }
}
