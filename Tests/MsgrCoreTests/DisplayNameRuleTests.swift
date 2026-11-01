import MsgrCore
import XCTest

/// MSGR-2.9-IOS / MSGR-2.12-IOS: a direct conversation's name is a nonblank profile name, else the known username, else
/// the chosen device contact's nonblank name, else nil ("Unknown") — never an aci or a number, never invented.
final class DisplayNameRuleTests: XCTestCase {
    func testAProfileNameWins() {
        XCTAssertEqual(DisplayNameRule.resolve(profileName: " Mara ", username: "mara.42"), "Mara")
    }

    func testABlankProfileNameFallsBackToTheUsername() {
        XCTAssertEqual(DisplayNameRule.resolve(profileName: "  ", username: "mara.42"), "mara.42")
        XCTAssertEqual(DisplayNameRule.resolve(profileName: nil, username: "mara.42"), "mara.42")
    }

    func testNothingKnownIsNil() {
        XCTAssertNil(DisplayNameRule.resolve(profileName: nil, username: nil))
        XCTAssertNil(DisplayNameRule.resolve(profileName: "", username: ""))
    }

    func testAnAciOrANumberIsNeverAUsernameFallback() {
        XCTAssertNil(DisplayNameRule.resolve(profileName: nil, username: "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"))
        XCTAssertNil(DisplayNameRule.resolve(profileName: nil, username: "+15550101234"))
    }

    // MARK: - MSGR-2.12-IOS: the device contact name is the third fallback

    func testTheProfileNameWinsOverTheUsernameAndTheContactName() {
        XCTAssertEqual(
            DisplayNameRule.resolve(profileName: "Mara Real", username: "mara.01", deviceContactName: "Mara Contact"),
            "Mara Real"
        )
    }

    func testTheUsernameWinsOverTheContactName() {
        XCTAssertEqual(
            DisplayNameRule.resolve(profileName: nil, username: "mara.01", deviceContactName: "Mara C"),
            "mara.01"
        )
        XCTAssertEqual(
            DisplayNameRule.resolve(profileName: "  ", username: "mara.01", deviceContactName: "Mara C"),
            "mara.01"
        )
    }

    func testTheContactNameIsUsedOnlyWhenNeitherOtherSourceExists() {
        XCTAssertEqual(DisplayNameRule.resolve(profileName: nil, username: nil, deviceContactName: "Mara C"), "Mara C")
        XCTAssertEqual(
            DisplayNameRule.resolve(profileName: "", username: "+15550101234", deviceContactName: " Mara Boone "),
            "Mara Boone",
            "an invalid username falls through to the trimmed contact name"
        )
    }

    func testABlankOrMissingContactNameIsNil() {
        XCTAssertNil(DisplayNameRule.resolve(profileName: nil, username: nil, deviceContactName: "  "))
        XCTAssertNil(DisplayNameRule.resolve(profileName: nil, username: nil, deviceContactName: nil))
    }
}
