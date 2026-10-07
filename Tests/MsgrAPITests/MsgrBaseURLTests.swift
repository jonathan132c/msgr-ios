import Foundation
import MsgrAPI
import XCTest

final class MsgrBaseURLTests: XCTestCase {
    func testHTTPSURLIsAccepted() {
        XCTAssertEqual(
            try MsgrBaseURL.validate("https://chat.msgr.app").get(),
            URL(string: "https://chat.msgr.app")
        )
    }

    func testPlainHTTPIsRefused() {
        XCTAssertEqual(MsgrBaseURL.validate("http://chat.msgr.app"), .failure(.notHTTPS("http://chat.msgr.app")))
    }

    func testMissingOrBlankIsRefused() {
        XCTAssertEqual(MsgrBaseURL.validate(nil), .failure(.missing))
        XCTAssertEqual(MsgrBaseURL.validate("  "), .failure(.missing))
        XCTAssertEqual(MsgrBaseURL.validate(42), .failure(.missing))
    }

    func testUnexpandedBuildSettingIsRefused() {
        XCTAssertEqual(MsgrBaseURL.validate("$(MSGR_BASE_URL)"), .failure(.malformed("$(MSGR_BASE_URL)")))
    }

    func testURLWithoutAHostIsRefused() {
        XCTAssertEqual(MsgrBaseURL.validate("https://"), .failure(.malformed("https://")))
    }

    func testKeyNameIsMSGRBaseURL() {
        XCTAssertEqual(MsgrBaseURL.infoPlistKey, "MSGR_BASE_URL")
    }
}
