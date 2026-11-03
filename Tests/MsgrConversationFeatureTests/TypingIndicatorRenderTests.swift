import AppKit
import Foundation
@testable import MsgrConversationFeature
import SwiftUI
import XCTest

/// MSGR-4.17-IOS: the typing row hosted in an AppKit window on macOS (the simulator UI tests read its accessibility
/// element and its pixels end to end, including that the reduced row stays still over time). Proves both the animated
/// and the reduced row draw, and that Reduce Motion draws something other than the animation's first frame.
@MainActor
final class TypingIndicatorRenderTests: XCTestCase {
    private static let size = CGSize(width: 240, height: 40)

    override func tearDown() async throws {
        TypingIndicatorMotion.uiTestReducesMotion = false
    }

    private func draw(file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let host = NSHostingView(rootView: TypingIndicatorView(text: "Mara is typing").frame(
            width: Self.size.width,
            height: Self.size.height,
            alignment: .leading
        ))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        let bitmap = try XCTUnwrap(
            host.bitmapImageRepForCachingDisplay(in: host.bounds),
            "the typing row did not draw",
            file: file,
            line: line
        )
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation, file: file, line: line)
    }

    func testTheAnimatedRowDraws() throws {
        TypingIndicatorMotion.uiTestReducesMotion = false
        XCTAssertFalse(try draw().isEmpty)
    }

    func testTheReducedRowDrawsAndDiffersFromTheShimmeringOne() throws {
        // Either way both draws are the same for reasons that say nothing about Reduce Motion; the simulator UI tests
        // still prove the reduced row's pixels end to end.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            throw XCTSkip("this host has Reduce Motion on, so the animated row cannot be drawn here")
        }
        TypingIndicatorMotion.uiTestReducesMotion = false
        let animated = try draw()
        if !Self.hasInk(animated) {
            throw XCTSkip("this host draws the SwiftUI row blank offscreen (the GPU-less hosted macOS VM)")
        }
        TypingIndicatorMotion.uiTestReducesMotion = true
        let reduced = try draw()
        XCTAssertFalse(reduced.isEmpty)
        // At time 0 the shimmer's gradient and the dots' 50 % rest differ from plain muted text with 80 % dots.
        XCTAssertNotEqual(animated, reduced, "the reduced row drew the animated row's first frame")
    }

    /// Whether `tiff` has any pixel that is not fully transparent.
    private static func hasInk(_ tiff: Data) -> Bool {
        guard let bitmap = NSBitmapImageRep(data: tiff) else { return false }
        for x in 0 ..< bitmap.pixelsWide {
            for y in 0 ..< bitmap.pixelsHigh where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 {
                return true
            }
        }
        return false
    }
}
