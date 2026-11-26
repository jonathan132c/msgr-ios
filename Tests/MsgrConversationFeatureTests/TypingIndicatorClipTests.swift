import AppKit
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-4.30-IOS: the typing row's OWN frame holds all of its ink — the label's descenders and the dots, at
/// rest, at the top of their bounce, mid receive-fade, under Reduce Motion and at an accessibility text size —
/// so the list only has to keep that frame on screen (the list half: ConversationTypingIndicatorUITests'
/// measured frame check and `ConversationScrollState.trailingRowChanged`). Each render lays the row out at its
/// own fitting size inside a margin and reads the inked pixel rows, so ink drawn past the frame is seen.
///
/// The design face is registered from App/Fonts first: an unregistered `Font.custom` falls back to a face
/// whose line box is exactly its point size, which measures a different row. These guard the row; they are
/// not the bug's red proof: the row's frame already held its ink before the fix (measured on the host).
@MainActor
final class TypingIndicatorClipTests: XCTestCase {
    private static let copy = "Mara is typing"
    /// The margin around the row, larger than any offset the row draws (the dots' 4 pt rise, the fade's 6 pt).
    private static let margin: CGFloat = 20
    /// One device pixel at the host's 2x backing scale, at most: anti-aliasing, not a clip.
    private static let slack: CGFloat = 0.5
    private static let origin = Date(timeIntervalSinceReferenceDate: 1000)
    private static let fonts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Fonts")

    private var clock = TypingIndicatorClipTests.origin

    override func setUp() async throws {
        // A second registration in the same process is refused with "already registered"; the lookup decides.
        let face = Self.fonts.appendingPathComponent("HankenGrotesk-Regular.ttf")
        CTFontManagerRegisterFontsForURL(face as CFURL, .process, nil)
        guard NSFont(name: MsgrFont.bodyRegular, size: ConversationStyle.systemSize) != nil else {
            XCTFail("\(MsgrFont.bodyRegular) is not registered from App/Fonts")
            return
        }
        TypingIndicatorClock.now = { [unowned self] in clock }
        TypingIndicatorMotion.testSystemReducesMotion = false
    }

    override func tearDown() async throws {
        TypingIndicatorClock.now = nil
        TypingIndicatorMotion.testSystemReducesMotion = nil
    }

    // MARK: Appear / animate / disappear

    func testTheFreshRowHoldsAllItsInk() throws {
        try assertInkInsideFrame(of: row(), elapsed: 0, note: "appearing")
    }

    func testAtTheTopOfTheFirstDotsBounceTheRowHoldsAllItsInk() throws {
        let peak = TypingIndicatorAnimation.dotPeriod * TypingIndicatorAnimation.dotPeakFraction
        XCTAssertEqual(TypingIndicatorAnimation.dotPhase(dot: 1, at: peak).rise, 1, accuracy: 0.001)
        try assertInkInsideFrame(of: row(), elapsed: peak, note: "the dot's peak")
    }

    /// The receive fade is the one teardown that keeps drawing (a stop or the 15 s expiry removes the row at once,
    /// pinned by ConversationModelMotionTests / ConversationTypingIndicatorUITests). It moves the row UP, so only the
    /// bottom edge is a clip question here.
    func testMidReceiveFadeTheRowsBottomInkStaysInside() throws {
        let half = MessageMotion.typingFadeDuration / 2
        let fading = TypingIndicatorView(text: Self.copy, fade: TypingFade(text: Self.copy, start: Self.origin))
        try assertInkInsideFrame(of: fading, elapsed: half, note: "mid-fade", checkTop: false)
    }

    func testUnderReduceMotionTheRowHoldsAllItsInk() throws {
        TypingIndicatorMotion.testSystemReducesMotion = true
        try assertInkInsideFrame(of: row(), elapsed: 0, note: "reduced motion")
    }

    // MARK: Dynamic Type

    /// The row sizes to its content: at an accessibility size it is taller than at the default size and still holds
    /// all of its ink (no fixed height that could under-measure).
    func testAtAnAccessibilityTextSizeTheRowGrowsAndHoldsAllItsInk() throws {
        let regular = fittingSize(of: row())
        let large = row().environment(\.dynamicTypeSize, .accessibility3)
        let grown = fittingSize(of: large)
        guard grown.height > regular.height else {
            throw XCTSkip("this host does not scale the caption with Dynamic Type; the simulator variant covers it")
        }
        try assertInkInsideFrame(of: large, elapsed: 0, note: "accessibility3")
    }

    // MARK: Helpers

    /// A row whose animation origin is `origin` (the DEBUG clock is read as the view is created).
    private func row() -> TypingIndicatorView {
        clock = Self.origin
        return TypingIndicatorView(text: Self.copy)
    }

    /// The row's own fitting size, read from a host laid out in a window like the one that draws it: once, in the
    /// whole `swift test` process, a bare host's `fittingSize` read 13 pt — the caption's point size, short of its
    /// line box — for the same row its siblings measured whole, and the "clip" it reported was that reading.
    private func fittingSize(of content: some View) -> CGSize {
        let host = NSHostingView(rootView: content)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    /// Lays `content` out at its own fitting size with the clock `elapsed` after `origin` and asserts every inked pixel
    /// row lies within the row's frame (a skip on a host that draws SwiftUI blank offscreen — never a pass).
    private func assertInkInsideFrame(
        of content: some View,
        elapsed: TimeInterval,
        note: String,
        checkTop: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let size = fittingSize(of: content)
        clock = Self.origin.addingTimeInterval(elapsed)
        guard let ink = try Self.inkRows(of: content, size: size) else {
            throw XCTSkip("this host draws the SwiftUI row blank offscreen (the GPU-less hosted macOS VM)")
        }
        XCTAssertLessThanOrEqual(
            ink.bottom,
            size.height + Self.slack,
            "\(note): ink \(ink.bottom - size.height) pt below the row's \(size.height) pt frame",
            file: file,
            line: line
        )
        if checkTop {
            XCTAssertGreaterThanOrEqual(ink.top, -Self.slack, "\(note): ink above the frame", file: file, line: line)
        }
    }

    /// The first and last inked pixel rows of `content`, in points from the top of its `size` frame, drawn inside a
    /// `margin` on every side; nil when nothing is inked.
    private static func inkRows(of content: some View, size: CGSize) throws -> (top: CGFloat, bottom: CGFloat)? {
        let canvas = CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
        let host = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .padding(margin)
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: canvas),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the row did not draw")
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsHigh) / canvas.height
        let inked = (0 ..< bitmap.pixelsHigh).filter { y in
            (0 ..< bitmap.pixelsWide).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
        }
        guard let top = inked.first, let bottom = inked.last else { return nil }
        return (CGFloat(top) / scale - margin, CGFloat(bottom + 1) / scale - margin)
    }
}
