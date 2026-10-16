import MsgrCore
import XCTest

/// MSGR-2.9-IOS: a direct conversation's name is a nonblank profile name, else the known username, else nil
/// ("Unknown") — never an aci or a number, never invented.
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
}
