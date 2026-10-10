import MsgrCore
import XCTest

/// Read receipts and typing indicators default ON until MSGR-4.8-IOS persists the user's choice.
final class PrivacyPreferencesTests: XCTestCase {
    func testDefaultsAreBothOn() {
        XCTAssertTrue(PrivacyPreferences.defaults.readReceipts)
        XCTAssertTrue(PrivacyPreferences.defaults.typingIndicators)
    }

    func testEachSwitchIsIndependent() {
        let off = PrivacyPreferences(readReceipts: false, typingIndicators: true)
        XCTAssertNotEqual(off, .defaults)
        XCTAssertFalse(off.readReceipts)
        XCTAssertTrue(off.typingIndicators)
    }
}
