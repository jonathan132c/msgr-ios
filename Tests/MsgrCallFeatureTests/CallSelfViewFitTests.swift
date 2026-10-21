import AppKit
import CoreText
@testable import MsgrCallFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-11.42-IOS: what the fixed 112 × 150 pt self-view draws fits inside it, MEASURED with the app's own faces
/// (registered from App/Fonts, as UIAppFonts registers them in the app) against the same CallStyle tokens the view
/// lays out with — never mere element presence.
@MainActor
final class CallSelfViewFitTests: XCTestCase {
    /// iOS's largest accessibility text size scales the body style from 17 pt to 53 pt (Apple's Dynamic Type table,
    /// what `UIFontMetrics.default` applies to `MsgrFont.scaled`). macOS's SwiftUI host does not apply Dynamic Type to
    /// custom fonts, so the scaled size is computed here and measured.
    private static let largestAccessibilityScale: CGFloat = 53.0 / 17.0

    private static let fonts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Fonts")

    /// The design face `name` from App/Fonts at `size`; fails loudly rather than measuring a fallback face.
    private func face(_ name: String, file: String, size: CGFloat) throws -> NSFont {
        // A second registration in the same process is refused with "already registered"; the lookup decides.
        CTFontManagerRegisterFontsForURL(Self.fonts.appendingPathComponent(file) as CFURL, .process, nil)
        return try XCTUnwrap(NSFont(name: name, size: size), "\(name) is not registered from \(file)")
    }

    private func size(_ text: String, _ font: NSFont) -> CGSize {
        NSAttributedString(string: text, attributes: [.font: font]).size()
    }

    /// Nit: "Camera off · muted" was truncated — the tile caption's chip leaves 76 pt for about 113 pt of text. Every
    /// self-view caption now fits whole, at most shrunk to the self-view's minimum scale, at the default text size AND
    /// at every larger Dynamic Type size: the caption grows with Dynamic Type (`UIFontMetrics`) only up to the
    /// self-view's cap, so the largest accessibility size measures the biggest it is ever drawn.
    func testEverySelfViewCaptionFitsItsChipWhole() throws {
        let layout = CallStyle.selfViewCaption
        let available = layout.textWidth(inTileWidth: CallStyle.selfViewWidth)
        let regular = "HankenGrotesk-Regular.ttf"

        let unscaled = try face(MsgrFont.bodyRegular, file: regular, size: CallStyle.captionSize)
        let longest = size(CallPresenter.selfCaption(isMuted: true, cameraActive: false), unscaled).width
        XCTAssertGreaterThan(
            longest,
            CallStyle.tileCaption.textWidth(inTileWidth: CallStyle.selfViewWidth),
            "the measurement no longer shows why the self-view needs its own caption layout"
        )
        let uncapped = CallStyle.captionSize * Self.largestAccessibilityScale
        XCTAssertLessThan(
            layout.captionSize(atScale: Self.largestAccessibilityScale),
            uncapped,
            "the self-view caption grows with Dynamic Type without bound"
        )
        for scale in [1, Self.largestAccessibilityScale] {
            let font = try face(MsgrFont.bodyRegular, file: regular, size: layout.captionSize(atScale: scale))
            for muted in [false, true] {
                for camera in [false, true] {
                    let caption = CallPresenter.selfCaption(isMuted: muted, cameraActive: camera)
                    let drawn = size(caption, font).width * layout.minScale
                    XCTAssertLessThanOrEqual(
                        drawn,
                        available,
                        "\"\(caption)\" is truncated in the self-view at Dynamic Type ×\(scale)"
                    )
                }
            }
        }
    }

    /// Nit: the initials in the fixed self-view grew without bound with Dynamic Type. At the largest accessibility
    /// size "You" overflows the 112 pt tile unshrunk, and fits on one line at `CallStyle.initialsMinScale`.
    func testTheSelfViewInitialsFitAtTheLargestAccessibilitySize() throws {
        let font = try face(
            MsgrFont.displayBold,
            file: "BricolageGrotesque-Bold.ttf",
            size: CallStyle.initialsSize * Self.largestAccessibilityScale
        )
        let unshrunk = size(CallPresenter.you, font)
        XCTAssertGreaterThan(unshrunk.width, CallStyle.selfViewWidth, "the overflow this guards against is gone")
        XCTAssertLessThanOrEqual(unshrunk.width * CallStyle.initialsMinScale, CallStyle.selfViewWidth)
        XCTAssertLessThanOrEqual(unshrunk.height * CallStyle.initialsMinScale, CallStyle.selfViewHeight)
    }

    /// The caption layout reaches the drawn tile: the self-view's compact chip draws differently from the artboard's.
    func testTheCaptionLayoutChangesTheDrawnTile() throws {
        func draw(_ layout: CallStyle.CaptionLayout) throws -> Data {
            let tile = CallTile(
                fill: CallStyle.selfTileFill,
                initials: CallPresenter.you,
                foreground: CallStyle.selfTileForeground,
                caption: CallPresenter.selfCaption(isMuted: true),
                captionLayout: layout
            )
            .frame(width: CallStyle.selfViewWidth, height: CallStyle.selfViewHeight)
            let host = NSHostingView(rootView: tile)
            host.frame = CGRect(x: 0, y: 0, width: CallStyle.selfViewWidth, height: CallStyle.selfViewHeight)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the tile did not draw")
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.tiffRepresentation)
        }
        XCTAssertEqual(try draw(CallStyle.selfViewCaption), try draw(CallStyle.selfViewCaption))
        XCTAssertNotEqual(try draw(CallStyle.tileCaption), try draw(CallStyle.selfViewCaption))
    }
}
