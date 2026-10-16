import MsgrCore
import XCTest

/// MSGR-2.9-IOS: the private profile's name and about text. Each bound is asserted on its own.
final class ProfileNameTests: XCTestCase {
    func testNameIsTrimmedAndRefusedWhenBlank() {
        XCTAssertEqual(ProfileName("  Mara Lindqvist \n")?.value, "Mara Lindqvist")
        XCTAssertNil(ProfileName(""))
        XCTAssertNil(ProfileName("   \n\t"))
    }

    func testNameIsCappedAtSixtyFourCharacters() {
        XCTAssertEqual(ProfileName.maxLength, 64)
        let long = String(repeating: "é", count: 80)
        XCTAssertEqual(ProfileName(long)?.value.count, 64)
        XCTAssertEqual(ProfileName(String(repeating: "a", count: 64))?.value.count, 64)
    }

    func testAboutMayBeEmptyAndIsCappedAtOneHundredForty() {
        XCTAssertEqual(ProfileAbout.maxLength, 140)
        XCTAssertEqual(ProfileAbout("  ")?.value, "")
        XCTAssertEqual(ProfileAbout.empty.value, "")
        XCTAssertEqual(ProfileAbout(" Out walking ")?.value, "Out walking")
        XCTAssertEqual(ProfileAbout(String(repeating: "x", count: 200))?.value.count, 140)
    }

    func testDescriptionsAreRedacted() throws {
        let name = try XCTUnwrap(ProfileName("Mara"))
        let about = try XCTUnwrap(ProfileAbout("Secret plans"))
        XCTAssertFalse("\(name)".contains("Mara"))
        XCTAssertFalse(String(reflecting: name).contains("Mara"))
        XCTAssertFalse("\(about)".contains("Secret"))
        XCTAssertFalse(String(reflecting: about).contains("Secret"))
    }
}
