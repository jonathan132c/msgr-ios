@testable import MsgrAppShell
import XCTest

/// The registration-lock expiry sentence: whole minutes rounded up, singular for one minute, and never
/// "about 0 minutes" once the lock has (nearly) run out.
final class PinEntryScreenCopyTests: XCTestCase {
    func testOneMillisecondReadsAsOneMinuteSingular() {
        XCTAssertEqual(PinEntryScreen.lockExpiry(1), "The lock expires in about 1 minute.")
    }

    func testExactlyOneMinuteReadsAsOneMinuteSingular() {
        XCTAssertEqual(PinEntryScreen.lockExpiry(60000), "The lock expires in about 1 minute.")
    }

    func testJustOverOneMinuteReadsAsTwoMinutesPlural() {
        XCTAssertEqual(PinEntryScreen.lockExpiry(60001), "The lock expires in about 2 minutes.")
    }

    func testZeroReadsAsLessThanAMinute() {
        XCTAssertEqual(PinEntryScreen.lockExpiry(0), "The lock expires in less than a minute.")
    }

    func testNegativeReadsAsLessThanAMinute() {
        XCTAssertEqual(PinEntryScreen.lockExpiry(-5000), "The lock expires in less than a minute.")
    }

    func testMinutesStillRoundUp() {
        XCTAssertEqual(PinEntryScreen.minutes(59999), 1)
        XCTAssertEqual(PinEntryScreen.minutes(120_000), 2)
        XCTAssertEqual(PinEntryScreen.minutes(-1), 0)
    }
}
