@testable import MsgrAppShell
import MsgrDesign
import XCTest

/// MSGR-32.10-IOS: the in-app banner's placement rule (design/msgr/TabletInAppNotification.dc.html).
final class InAppBannerPlacementTests: XCTestCase {
    func testRegularCardIs440Centred() {
        let placement = InAppBannerPlacement.frame(in: CGSize(width: 1180, height: 820), regular: true)
        XCTAssertEqual(placement.width, 440)
        XCTAssertEqual(placement.top, 28)
    }

    func testCompactUnchanged() {
        let placement = InAppBannerPlacement.frame(in: CGSize(width: 390, height: 844), regular: false)
        XCTAssertEqual(placement.width, 370)
        XCTAssertEqual(placement.top, 54)
    }

    func testRegularNarrowWindowKeepsSideInsets() {
        let placement = InAppBannerPlacement.frame(in: CGSize(width: 400, height: 800), regular: true)
        XCTAssertEqual(placement.width, 380)
        XCTAssertEqual(placement.top, 28)
    }

    func testTabletTokens() {
        XCTAssertEqual(InAppBannerMetric.regularWidth, 440)
        XCTAssertEqual(InAppBannerMetric.regularTop, 28)
    }
}
