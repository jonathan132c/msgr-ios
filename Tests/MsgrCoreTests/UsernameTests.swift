import MsgrCore
import XCTest

/// MSGR-4.9-IOS: the nickname rule is the server's `[a-z_][a-z0-9_]{2,31}` after case-folding, applied locally so a
/// refused name never reaches the network (AC2), and a username is a nickname plus a two-digit discriminator 01...99.
final class UsernameTests: XCTestCase {
    // MARK: - Nickname (AC2)

    func testTooShortAndLeadingDigitNicknamesAreRefused() {
        XCTAssertNil(Nickname("ab"), "two characters is below the 3-character minimum")
        XCTAssertNil(Nickname("9abc"), "a nickname never starts with a digit")
    }

    func testNicknamesAreCaseFoldedAndTrimmed() {
        XCTAssertEqual(Nickname("Rowan")?.value, "rowan")
        XCTAssertEqual(Nickname("  ROWAN_9\n")?.value, "rowan_9")
        XCTAssertEqual(Nickname("_ab")?.value, "_ab")
        XCTAssertEqual(Nickname("abc")?.value, "abc")
    }

    func testNicknameLengthIsThreeToThirtyTwo() {
        XCTAssertEqual(Nickname.minLength, 3)
        XCTAssertEqual(Nickname.maxLength, 32)
        let longest = "a" + String(repeating: "b", count: 31)
        XCTAssertEqual(Nickname(longest)?.value, longest)
        XCTAssertNil(Nickname(longest + "c"), "33 characters is over the maximum")
        XCTAssertNil(Nickname(""))
    }

    func testNicknamesRefuseAnythingOutsideTheServerAlphabet() {
        XCTAssertNil(Nickname("row an"))
        XCTAssertNil(Nickname("rowan.42"), "the dot belongs to the username, not the nickname")
        XCTAssertNil(Nickname("rowan-x"))
        XCTAssertNil(Nickname("rówan"), "precomposed non-ASCII")
        XCTAssertNil(Nickname("ra\u{301}wan"), "decomposed non-ASCII sorts between a and z")
        XCTAssertNil(Nickname("ｒｏｗａｎ"), "full-width letters are not ASCII")
        XCTAssertNil(Nickname("abc١"), "Arabic-Indic digits are not ASCII")
    }

    // MARK: - Username

    func testUsernamesAreCanonicalised() throws {
        let username = try XCTUnwrap(Username(" Rowan.42 "))
        XCTAssertEqual(username.value, "rowan.42")
        XCTAssertEqual(username.nickname.value, "rowan")
        XCTAssertEqual(username.discriminator, "42")
        XCTAssertEqual(username.suffix, ".42")
        XCTAssertEqual(Username("rowan.42"), username)
        XCTAssertEqual(Username("a_b.01")?.value, "a_b.01")
        XCTAssertEqual(Username("abc.99")?.value, "abc.99")
    }

    func testUsernamesNeedAValidNicknameAndTwoDigitsFromOneToNinetyNine() {
        XCTAssertNil(Username("rowan"), "no discriminator")
        XCTAssertNil(Username("rowan."), "empty discriminator")
        XCTAssertNil(Username("rowan.4"), "one digit")
        XCTAssertNil(Username("rowan.420"), "three digits")
        XCTAssertNil(Username("rowan.00"), "discriminators start at 01")
        XCTAssertNil(Username("rowan.4a"))
        XCTAssertNil(Username("ab.42"), "the nickname is too short")
        XCTAssertNil(Username("9abc.42"), "the nickname starts with a digit")
        XCTAssertNil(Username("ro.wan.42"), "split at the last dot leaves an invalid nickname")
        XCTAssertNil(Username("rowan .42"), "whitespace inside the name")
        XCTAssertNil(Username(""))
    }

    func testDescriptionsNeverCarryTheName() throws {
        let nickname = try XCTUnwrap(Nickname("rowan"))
        let username = try XCTUnwrap(Username("rowan.42"))
        for text in ["\(nickname)", String(reflecting: nickname), "\(username)", String(reflecting: username)] {
            XCTAssertFalse(text.contains("rowan"), text)
            XCTAssertFalse(text.contains("42"), text)
        }
    }
}
