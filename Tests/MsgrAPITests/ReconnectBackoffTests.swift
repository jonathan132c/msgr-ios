@testable import MsgrAPI
import XCTest

/// MSGR-4.7-IOS: the websocket reconnect schedule and its ±20 % jitter.
final class ReconnectBackoffTests: XCTestCase {
    func testDelaysDoubleFromOneSecondAndCapAtSixty() {
        let delays = (1 ... 9).map { ReconnectBackoff.delay(afterFailures: $0) }

        XCTAssertEqual(
            delays,
            [1, 2, 4, 8, 16, 32, 60, 60, 60].map { Duration.seconds($0) }
        )
        XCTAssertEqual(ReconnectBackoff.delay(afterFailures: 0), .seconds(1), "a zero count reads as the first failure")
        XCTAssertEqual(ReconnectBackoff.delay(afterFailures: 500), ReconnectBackoff.cap)
    }

    func testRandomJitterStaysWithinTwentyPercentAndNoJitterIsTheIdentity() {
        let base = Duration.seconds(10)
        for _ in 0 ..< 500 {
            let jittered = ReconnectBackoff.randomJitter(base)
            XCTAssertGreaterThanOrEqual(jittered, .seconds(8))
            XCTAssertLessThanOrEqual(jittered, .seconds(12))
        }
        XCTAssertEqual(ReconnectBackoff.noJitter(base), base)
        XCTAssertEqual(ReconnectBackoff.jitterFraction, 0.2)
    }
}
