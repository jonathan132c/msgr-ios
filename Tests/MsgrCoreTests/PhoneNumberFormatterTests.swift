import MsgrCore
import XCTest

final class PhoneNumberFormatterTests: XCTestCase {
    func testNANPPartialNumber() {
        XCTAssertEqual(PhoneNumberFormatter.format("+1555010"), "+1 (555) 010")
        XCTAssertEqual(PhoneNumberFormatter.format("+1 (555) 010"), "+1 (555) 010")
    }

    func testNANPFullNumber() {
        XCTAssertEqual(PhoneNumberFormatter.format("+15550101234"), "+1 (555) 010-1234")
    }

    func testNANPLeavesTheClosingParenOffUntilAFourthDigit() {
        XCTAssertEqual(PhoneNumberFormatter.format("+1"), "+1")
        XCTAssertEqual(PhoneNumberFormatter.format("+15"), "+1 (5")
        XCTAssertEqual(PhoneNumberFormatter.format("+1555"), "+1 (555")
        XCTAssertEqual(PhoneNumberFormatter.format("+1 (555)"), "+1 (555", "a typed \")\" is absorbed")
        XCTAssertEqual(PhoneNumberFormatter.format("+15550"), "+1 (555) 0")
    }

    func testTypingKeystrokeByKeystrokeEndsAtTheFormattedNumber() {
        var field = ""
        for character in "+1 (555) 010-1234" {
            field = PhoneNumberFormatter.format(field + String(character))
        }
        XCTAssertEqual(field, "+1 (555) 010-1234")
    }

    func testOtherCodesUseSpaceGroupsOfThree() {
        XCTAssertEqual(PhoneNumberFormatter.format("+447700900123"), "+44 770 090 012 3")
        XCTAssertEqual(PhoneNumberFormatter.format("+33612"), "+33 612")
    }

    func testSwissNumberFormatsAsTypedAndStillParses() {
        var field = ""
        for character in "+41791234567" {
            field = PhoneNumberFormatter.format(field + String(character))
        }
        XCTAssertEqual(field, "+41 791 234 567")
        XCTAssertEqual(PhoneNumberFormatter.format(field), field)
        XCTAssertEqual(E164(field)?.value, "+41791234567")
    }

    func testUnknownCodeKeepsDigitsBehindPlus() {
        XCTAssertEqual(PhoneNumberFormatter.format("+999"), "+999")
    }

    func testAddsAPlusAndDropsEverythingButDigits() {
        XCTAssertEqual(PhoneNumberFormatter.format("1555"), "+1 (555")
        XCTAssertEqual(PhoneNumberFormatter.format("abc"), "")
        XCTAssertEqual(PhoneNumberFormatter.format(""), "")
    }

    func testALonePlusIsKeptSoTheFirstKeystrokeIsNotErased() {
        XCTAssertEqual(PhoneNumberFormatter.format("+"), "+")
        XCTAssertEqual(PhoneNumberFormatter.format(" + "), "+")
    }

    func testCapsAtFifteenDigits() {
        let formatted = PhoneNumberFormatter.format("+4912345678901234567")
        XCTAssertEqual(formatted.filter(\.isNumber).count, E164.maxDigits)
    }

    func testIsIdempotent() {
        for input in ["+1555010", "+15550101234", "+447700900123", "+999", "+1", "+491234567890123"] {
            let once = PhoneNumberFormatter.format(input)
            XCTAssertEqual(PhoneNumberFormatter.format(once), once, input)
        }
    }

    func testFormattedFullNumberStillParsesAsE164() {
        XCTAssertEqual(E164(PhoneNumberFormatter.format("+15550101234"))?.value, "+15550101234")
        XCTAssertEqual(E164(PhoneNumberFormatter.format("+447700900123"))?.value, "+447700900123")
    }
}
