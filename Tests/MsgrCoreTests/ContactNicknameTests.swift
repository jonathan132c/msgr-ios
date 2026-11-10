import MsgrCore
import XCTest

/// MSGR-18.5-IOS: a contact nickname is trimmed, 1–32 user-perceived characters (grapheme clusters, never UTF-16
/// units), and redacted in descriptions.
final class ContactNicknameTests: XCTestCase {
    func testTheValueIsTrimmed() {
        XCTAssertEqual(ContactNickname("  Mars \n")?.value, "Mars")
    }

    func testABlankNicknameIsRefused() {
        XCTAssertNil(ContactNickname(""))
        XCTAssertNil(ContactNickname("    "))
        XCTAssertNil(ContactNickname("\n\t"))
    }

    func testThirtyTwoCharactersAreTheLimit() {
        XCTAssertEqual(ContactNickname.maxLength, 32)
        let thirtyTwo = String(repeating: "m", count: 32)
        XCTAssertEqual(ContactNickname(thirtyTwo)?.value, thirtyTwo)
        XCTAssertNil(ContactNickname(thirtyTwo + "m"))
    }

    func testCharactersAreGraphemeClustersNotUTF16Units() {
        // A flag is 2 scalars / 4 UTF-16 units; a family emoji is 7 scalars / 11 UTF-16 units. Each is ONE character.
        let flags = String(repeating: "🇳🇬", count: 32)
        XCTAssertEqual(flags.utf16.count, 128)
        XCTAssertEqual(ContactNickname(flags)?.value, flags)
        XCTAssertNil(ContactNickname(flags + "🇳🇬"))
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 32)
        XCTAssertNotNil(ContactNickname(family))
    }

    func testCappedKeepsTheFirstThirtyTwoCharacters() {
        let typed = String(repeating: "x", count: 33)
        XCTAssertEqual(ContactNickname.capped(typed), String(repeating: "x", count: 32))
        XCTAssertEqual(ContactNickname.capped(String(repeating: "🇳🇬", count: 33)).count, 32)
        XCTAssertEqual(ContactNickname.capped("Mars"), "Mars")
    }

    func testTheDescriptionIsRedacted() throws {
        let nickname = try XCTUnwrap(ContactNickname("Mars-SECRET"))
        XCTAssertFalse("\(nickname)".contains("Mars"))
        XCTAssertFalse(String(reflecting: nickname).contains("Mars"))
    }
}
