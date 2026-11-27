@testable import MsgrConversationFeature
import SwiftUI
import XCTest

/// MSGR-11.195-IOS: a quick-reaction label renders and ink-scans its emoji once per (emoji, magnification, display
/// scale, Dynamic Type size), not on every body run. Pinned on object identity: a cache hit hands back the very
/// `CGImage` the first render made, while a fresh render is always a new object. QuickReactionRenderTests, unedited,
/// pins that the cached glyph still measures exactly what the uncached render drew.
final class QuickReactionCacheTests: XCTestCase {
    private static let scale: CGFloat = 2

    @MainActor
    private func ink(
        _ emoji: String = "❤️",
        magnification: CGFloat = ConversationStyle.quickReactionEmojiScale,
        displayScale: CGFloat = scale,
        dynamicTypeSize: DynamicTypeSize = .large
    ) throws -> CGImage {
        try XCTUnwrap(
            QuickReactionLabel.inkImage(
                emoji,
                magnification: magnification,
                displayScale: displayScale,
                dynamicTypeSize: dynamicTypeSize
            ),
            "\(emoji) did not render"
        )
    }

    @MainActor
    func testTheSameKeyReturnsTheSameRender() throws {
        let first = try ink()
        let again = try ink()
        XCTAssertTrue(first === again, "the second call rendered the emoji again")
    }

    @MainActor
    func testEveryQuickReactionIsCached() throws {
        for emoji in ConversationPresenter.quickReactions {
            let first = try ink(emoji)
            let again = try ink(emoji)
            XCTAssertTrue(first === again, "\(emoji) was rendered twice")
        }
    }

    /// A changed magnification, screen density or Dynamic Type size is its own render, so a Dynamic Type change
    /// still redraws the glyph exactly where the uncached label did.
    @MainActor
    func testADifferentKeyIsItsOwnRender() throws {
        let first = try ink()
        let unmagnified = try ink(magnification: 1)
        let denser = try ink(displayScale: 3)
        let larger = try ink(dynamicTypeSize: .accessibility2)
        let otherEmoji = try ink("👍")
        XCTAssertFalse(first === unmagnified, "magnification")
        XCTAssertFalse(first === denser, "display scale")
        XCTAssertFalse(first === larger, "dynamic type size")
        XCTAssertFalse(first === otherEmoji, "emoji")
    }
}
