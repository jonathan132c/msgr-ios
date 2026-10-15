import MsgrCore
import XCTest

final class ReactionEmojiTests: XCTestCase {
    func testCommonEmojiFormsAreAccepted() {
        for value in ["👍", "❤️", "👍🏽", "👩🏽‍💻", "👨‍👩‍👧‍👦", "🏳️‍🌈", "❤️‍🔥", "🇨🇦", "1️⃣", "#️⃣"] {
            XCTAssertTrue(ReactionEmoji.isValid(value), value)
        }
    }

    func testControlsMalformedAndOversizedGraphemesAreRejected() {
        for value in [
            "",
            "hello",
            "a",
            "1",
            "👍👍",
            "👍\u{202E}",
            "👍\u{0301}",
            "🏽",
            "🇨",
            "👍\u{200D}",
            "🔥🏽",
            "👍🏽🏽",
            "👍\u{FE0F}\u{FE0F}",
            "👩" + String(repeating: "\u{200D}👩", count: 20),
        ] {
            XCTAssertFalse(ReactionEmoji.isValid(value), value.debugDescription)
        }
    }
}
