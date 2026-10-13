import MsgrCore
import XCTest

final class SafetyNumberDigitsTests: XCTestCase {
    private let sixty = "300354477692869396892869876765458257569162576843440918079131"

    func testAcceptsExactlySixtyDigits() {
        XCTAssertEqual(SafetyNumberDigits(sixty)?.value, sixty)
        XCTAssertEqual(SafetyNumberDigits.length, 60)
    }

    func testStripsWhitespaceBetweenGroups() {
        let grouped = "30035 44776 92869 39689 28698 76765\n45825 75691 62576 84344 09180 79131 "
        XCTAssertEqual(SafetyNumberDigits(grouped)?.value, sixty)
    }

    func testRejectsTheWrongLengthAndNonDigits() {
        XCTAssertNil(SafetyNumberDigits(String(sixty.dropLast())))
        XCTAssertNil(SafetyNumberDigits(sixty + "1"))
        XCTAssertNil(SafetyNumberDigits(String(sixty.dropLast()) + "a"))
        XCTAssertNil(SafetyNumberDigits(String(sixty.dropLast()) + "٣"))
        XCTAssertNil(SafetyNumberDigits(""))
    }

    func testGroupsAreTwelveGroupsOfFiveInOrder() throws {
        let digits = try XCTUnwrap(SafetyNumberDigits(sixty))

        XCTAssertEqual(digits.groups.count, 12)
        XCTAssertEqual(SafetyNumberDigits.groupCount, 12)
        XCTAssertTrue(digits.groups.allSatisfy { $0.count == 5 })
        XCTAssertEqual(digits.groups.first, "30035")
        XCTAssertEqual(digits.groups.last, "79131")
        XCTAssertEqual(digits.groups.joined(), sixty)
    }
}
