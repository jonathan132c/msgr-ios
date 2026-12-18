import MsgrDesign
import XCTest

/// MSGR-33.7-IOS: the warning dot's metrics. 25 % of the avatar's diameter, never under 8 pt, with a 2 pt ring.
final class TokensScreenshotDotTests: XCTestCase {
    func testTheMetricsAreTheTicketsValues() {
        XCTAssertEqual(MsgrMetric.screenshotDotRatio, 0.25)
        XCTAssertEqual(MsgrMetric.screenshotDotMinDiameter, 8)
        XCTAssertEqual(MsgrMetric.screenshotDotRing, 2)
    }

    func testTheDiameterIsAQuarterOfTheAvatarWithAnEightPointFloor() {
        XCTAssertEqual(MsgrMetric.screenshotDotDiameter(avatar: 96), 24)
        XCTAssertEqual(MsgrMetric.screenshotDotDiameter(avatar: 48), 12)
        XCTAssertEqual(MsgrMetric.screenshotDotDiameter(avatar: 36), 9)
        XCTAssertEqual(MsgrMetric.screenshotDotDiameter(avatar: 32), 8)
        XCTAssertEqual(MsgrMetric.screenshotDotDiameter(avatar: 24), 8, "the floor")
        XCTAssertEqual(MsgrMetric.screenshotDotDiameter(avatar: 0), 8)
    }
}
