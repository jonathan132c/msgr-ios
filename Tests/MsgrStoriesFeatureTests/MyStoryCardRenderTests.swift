import AppKit
import MsgrDesign
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-23.17-IOS: the My story card drawn in an AppKit window. The active state's ring and preview are MEASURED in the
/// rendered pixels — accent on the circle around the image, the story's own background inside it, the plus badge gone
/// — and the inactive state still draws the plus badge with no accent ring. The image tile sits at x 20…76, y 24…80
/// (card inset 12 + padding 8, card top 14 + padding 10, a 56 pt tile), so its centre is (48, 52).
@MainActor
final class MyStoryCardRenderTests: XCTestCase {
    private static let size = CGSize(width: 390, height: 100)
    private static let center = CGPoint(x: 48, y: 52)
    private static let story = OwnStory(
        id: "s", kind: .text, body: "First story", background: "#1F5F8B", font: "display",
        timestamp: 1, expiresAt: 2
    )

    /// Points on the ring's stroke (2.5 pt wide, its middle 1.25 pt inside the 56 pt tile) around the right half,
    /// clear of the badge at the bottom-left corner.
    private static var ringPoints: [CGPoint] {
        stride(from: -80.0, through: 80.0, by: 10.0).map { degrees in
            let radians = degrees * .pi / 180
            return CGPoint(x: center.x + 26.75 * cos(radians), y: center.y - 26.75 * sin(radians))
        }
    }

    /// The plus badge's leading interior strip (24 pt at the tile's bottom-left, offset 4 pt out and down, so x 16…40,
    /// y 60…84; inside its 3 pt border; left of the 12 pt glyph at x 22…34), outside the tile's circle.
    private static var badgePoints: [CGPoint] {
        stride(from: 19.5, through: 21.5, by: 1.0).flatMap { x in
            stride(from: 63.5, through: 80.5, by: 1.0).map { y in CGPoint(x: x, y: y) }
        }
    }

    func testTheActiveStateDrawsAnAccentRingAroundTheStorysOwnBackground() throws {
        try Self.skipOnHostedRunner()
        let active = try draw(MyStoryCard(initials: "RO", story: Self.story))

        let ring = try Self.ringPoints.filter { try isAccent(color(in: active, at: $0)) }.count
        XCTAssertGreaterThanOrEqual(ring, Self.ringPoints.count * 8 / 10, "no accent ring around the image")
        // MSGR-27.7-IOS (AC5): the ring is the FLAT accent (MSGR-27.13-IOS dark #F2F4F1) as this rasterizer draws
        // it — a flat swatch of the token, sampled the same way — never the fade.
        let swatch = try color(in: draw(Rectangle().fill(StoriesStyle.activeRing)), at: Self.center)
        let flat = try Self.ringPoints.filter { try isFlat(color(in: active, at: $0), like: swatch) }.count
        XCTAssertGreaterThanOrEqual(flat, Self.ringPoints.count * 8 / 10, "the ring is not the flat accent #F2F4F1")
        // Inside the ring, above the text, is the story's Ocean background (#1F5F8B): blue above red and green.
        let preview = try color(in: active, at: CGPoint(x: 48, y: 33))
        XCTAssertGreaterThan(preview.blueComponent, preview.redComponent, "preview background: \(preview)")
        XCTAssertGreaterThan(preview.blueComponent, preview.greenComponent, "preview background: \(preview)")
        let badge = try Self.badgePoints.filter { try isAccent(color(in: active, at: $0)) }.count
        XCTAssertEqual(badge, 0, "the plus badge is still drawn")
    }

    func testTheInactiveStateKeepsThePlusBadgeAndNoAccentRing() throws {
        try Self.skipOnHostedRunner()
        let inactive = try draw(MyStoryCard(initials: "RO"))

        let badge = try Self.badgePoints.filter { try isAccent(color(in: inactive, at: $0)) }.count
        // The badge's rounded corners (radius 9) leave a few of the strip's end points on the card.
        XCTAssertGreaterThanOrEqual(badge, Self.badgePoints.count / 2, "the plus badge is missing")
        let ring = try Self.ringPoints.filter { try isAccent(color(in: inactive, at: $0)) }.count
        XCTAssertEqual(ring, 0, "an accent ring is drawn with no active story")
    }

    func testThePreviewReadsAsTheStorysText() {
        XCTAssertEqual(MyStoryCard.previewLabel(Self.story), "First story")
        XCTAssertEqual(
            MyStoryCard.previewLabel(OwnStory(id: "p", kind: .photo, caption: "Beach", timestamp: 1, expiresAt: 2)),
            "Photo, Beach"
        )
        XCTAssertEqual(
            MyStoryCard.previewLabel(OwnStory(id: "v", kind: .video, timestamp: 1, expiresAt: 2)), "Video"
        )
    }

    /// The dark accent family after rendering and colour conversion (MSGR-27.13-IOS: the flat ring #F2F4F1, the badge's
    /// fade #FFFFFF → #CDD3CF): a bright, near-neutral light grey — never the dark surface, the dark avatar tile, the
    /// grey own ring or the saturated Ocean preview (#1F5F8B).
    private func isAccent(_ color: NSColor) -> Bool {
        let channels = [color.redComponent, color.greenComponent, color.blueComponent]
        guard let low = channels.min(), let high = channels.max() else { return false }
        return low > 0.7 && high - low < 0.1
    }

    /// `color` is `swatch` (the flat accent as drawn), within rendering and antialiasing tolerance.
    private func isFlat(_ color: NSColor, like swatch: NSColor) -> Bool {
        abs(color.redComponent - swatch.redComponent) < 0.06
            && abs(color.greenComponent - swatch.greenComponent) < 0.06
            && abs(color.blueComponent - swatch.blueComponent) < 0.06
    }

    /// The hosted macOS runner (GitHub Actions, Xcode 26.6) draws neither the accent ring nor the plus badge into the
    /// cached bitmap (0 of the sampled points), while local Macs do; these two pixel checks run locally (and in the
    /// lane's narrow gate whenever the card or this file changes) until the hosted render matches.
    private static func skipOnHostedRunner() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
            "MyStoryCard pixel checks do not render on the hosted macOS runner"
        )
    }

    /// Drawn in the dark appearance, so the adaptive tokens resolve to their dark variants on any host.
    private func draw(_ content: some View) throws -> NSBitmapImageRep {
        let host = NSHostingView(
            rootView: content.frame(width: Self.size.width, height: Self.size.height, alignment: .top)
                .background(StoriesStyle.background)
                .environment(\.colorScheme, .dark)
        )
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the card did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// The colour at `point` from the top-left corner.
    private func color(in bitmap: NSBitmapImageRep, at point: CGPoint) throws -> NSColor {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let raw = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        return try XCTUnwrap(raw.usingColorSpace(.sRGB))
    }
}
