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
            "😶\u{200D}🌫",
            "👩" + String(repeating: "\u{200D}👩", count: 20),
        ] {
            XCTAssertFalse(ReactionEmoji.isValid(value), value.debugDescription)
        }
    }

    func testSubdivisionFlagRemainsOutsideAcceptedReactionSyntax() {
        let englandFlag = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
        XCTAssertFalse(ReactionEmoji.isValid(englandFlag))
    }

    func testMessageEmojiIncludeQualifiedAndUnqualifiedZWJSequencesAndSubdivisionFlags() throws {
        let englandFlag = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
        for value in [englandFlag, "👩🏿‍❤️‍💋‍👩🏻", "😶\u{200D}🌫", "😶\u{200D}🌫\u{FE0F}", "❤\u{200D}🔥", "🧑🏽‍🩰"] {
            XCTAssertEqual(value.count, 1)
            XCTAssertTrue(try EmojiGrapheme.isEmoji(XCTUnwrap(value.first)), value)
        }
    }

    func testMessageEmojiRejectTextPresentationAndMalformedGraphemes() throws {
        let malformed = [
            "🌫", "😶\u{200D}🌫\u{FE0E}", "🌫\u{200D}", "👍\u{200D}©", "©\u{200D}®",
            "👩" + String(repeating: "\u{200D}👩", count: 12), "👍" + String(repeating: "\u{0301}", count: 4096),
        ]
        for value in malformed {
            XCTAssertEqual(value.count, 1)
            XCTAssertFalse(try EmojiGrapheme.isEmoji(XCTUnwrap(value.first)), value)
        }
    }

    func testZWJLookupIncludesBothEndsOfTheTableAndItsLongestSequence() {
        for emoji: Character in ["⛓‍💥", "🫱🏿‍🫲🏾", "👨🏻‍❤️‍💋‍👨🏻"] {
            XCTAssertTrue(EmojiGrapheme.isEmoji(emoji), String(emoji))
        }
        XCTAssertFalse(EmojiGrapheme.isEmoji("👨🏻‍❤️‍💋‍👨🏻‍👩"))
    }

    func testReactionByteLimitIncludesAnEmojiOfExactly64Bytes() {
        let atLimit = String(repeating: "👩\u{200D}", count: 8) + "👩🏽"
        XCTAssertEqual(atLimit.count, 1)
        XCTAssertEqual(atLimit.utf8.count, 64)
        XCTAssertTrue(ReactionEmoji.isValid(atLimit))
        XCTAssertFalse(ReactionEmoji.isValid(atLimit + "\u{200D}👩"))
    }
}
