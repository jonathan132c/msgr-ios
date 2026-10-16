import MsgrCore
import XCTest

final class E164Tests: XCTestCase {
    func testNormalisesSpacesParensDashesAndDots() {
        XCTAssertEqual(E164("+1 (555) 010-1234")?.value, "+15550101234")
        XCTAssertEqual(E164(" +44 7700.900-123 ")?.value, "+447700900123")
    }

    func testRecordsTheCallingCodeAndNationalNumber() throws {
        let number = try XCTUnwrap(E164("+447700900123"))
        XCTAssertEqual(number.callingCode.dialCode, "44")
        XCTAssertEqual(number.nationalNumber, "7700900123")
    }

    func testRequiresALeadingPlus() {
        XCTAssertNil(E164("15550101234"))
        XCTAssertNil(E164("(555) 010-1234"))
    }

    func testRefusesLettersAndOtherSymbols() {
        XCTAssertNil(E164("+1555010123a"))
        XCTAssertNil(E164("+1/555/010/1234"))
        XCTAssertNil(E164("++15550101234"))
    }

    func testRefusesAnUnknownCallingCode() {
        XCTAssertNil(E164("+9995550101234"))
        XCTAssertNil(E164("+0555010123"))
    }

    func testNANPNeedsExactlyTenNationalDigits() {
        XCTAssertNil(E164("+1555010"), "the 7-digit prefix the number screen starts from is not yet valid")
        XCTAssertNil(E164("+1555010123"))
        XCTAssertNotNil(E164("+15550101234"))
        XCTAssertNil(E164("+155501012345"))
    }

    func testNationalLengthFollowsTheCallingCode() {
        XCTAssertNotNil(E164("+33612345678"), "France: 9 national digits")
        XCTAssertNil(E164("+3361234567"))
        XCTAssertNil(E164("+336123456789"))
    }

    func testSwissNumbersUseThePickerCallingCodeAndNineNationalDigits() throws {
        let code = try XCTUnwrap(CallingCode.all.first { $0.region == "CH" })
        XCTAssertEqual(code.displayName, "Switzerland")
        XCTAssertEqual(code.prefix, "+41")
        XCTAssertEqual(code.nationalDigits, 9 ... 9)
        for input in ["+41791234567", "+41 79 123 45 67", "+41 32 765 43 21"] {
            let number = try XCTUnwrap(E164(input))
            XCTAssertEqual(number.callingCode, code)
            XCTAssertEqual(number.nationalNumber.count, 9)
        }
        XCTAssertEqual(E164("+41 79 123 45 67")?.value, "+41791234567")
        XCTAssertNil(E164("+4179123456"), "eight national digits are incomplete")
        XCTAssertNil(E164("+417912345678"), "ten national digits are too many")
        XCTAssertNil(E164("+410791234567"), "the domestic trunk zero must be omitted after +41")
    }

    func testNationalNumberMayNotStartWithZero() {
        XCTAssertNil(E164("+440700900123"))
    }

    func testCapsTheTotalAtFifteenDigits() {
        XCTAssertEqual(E164.maxDigits, 15)
        XCTAssertNotNil(E164("+491234567890123"), "15 digits in total")
        XCTAssertNil(E164("+4912345678901234"), "16 digits in total")
    }

    func testDescriptionIsRedacted() throws {
        let number = try XCTUnwrap(E164("+15550101234"))
        XCTAssertFalse("\(number)".contains("555"))
        XCTAssertFalse(String(reflecting: number).contains("555"))
    }

    func testCallingCodeTableKeepsEveryRowWithinFifteenDigits() {
        XCTAssertFalse(CallingCode.all.isEmpty)
        XCTAssertEqual(CallingCode.all.first, CallingCode.unitedStates)
        for code in CallingCode.all {
            XCTAssertTrue((1 ... 3).contains(code.dialCode.count), code.region)
            XCTAssertNotEqual(code.dialCode.first, "0", code.region)
            XCTAssertLessThanOrEqual(code.dialCode.count + code.nationalDigits.upperBound, E164.maxDigits, code.region)
        }
        XCTAssertEqual(Set(CallingCode.all.map(\.region)).count, CallingCode.all.count, "regions are unique ids")
    }
}
