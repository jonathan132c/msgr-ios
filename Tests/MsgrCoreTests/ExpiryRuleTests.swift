import Foundation
import MsgrCore
import XCTest

/// MSGR-5.3-IOS: the two countdown rules, pinned on explicit instants (no clock): an outgoing message expires `timer`
/// after it was sent, an incoming one `timer` after it was read and never before.
final class ExpiryRuleTests: XCTestCase {
    private let sentAt = Date(timeIntervalSince1970: 1_700_000_000)

    func testOutgoingExpiresTimerAfterSend() {
        XCTAssertEqual(
            ExpiryRule.outgoingExpiry(sentAt: sentAt, timerSeconds: 30),
            sentAt.addingTimeInterval(30)
        )
    }

    func testOutgoingWithoutATimerNeverExpires() {
        XCTAssertNil(ExpiryRule.outgoingExpiry(sentAt: sentAt, timerSeconds: nil))
        XCTAssertNil(ExpiryRule.outgoingExpiry(sentAt: sentAt, timerSeconds: 0))
        XCTAssertNil(ExpiryRule.outgoingExpiry(sentAt: sentAt, timerSeconds: -5))
    }

    func testIncomingHasNoExpiryUntilRead() {
        XCTAssertNil(ExpiryRule.incomingExpiry(readAt: nil, timerSeconds: 30))
    }

    func testIncomingExpiresTimerAfterRead() {
        let readAt = sentAt.addingTimeInterval(100)
        XCTAssertEqual(
            ExpiryRule.incomingExpiry(readAt: readAt, timerSeconds: 30),
            sentAt.addingTimeInterval(130)
        )
        XCTAssertNil(ExpiryRule.incomingExpiry(readAt: readAt, timerSeconds: 0))
    }

    func testIsExpiredAtOrAfterTheInstant() {
        let expiry = sentAt.addingTimeInterval(1)
        XCTAssertFalse(ExpiryRule.isExpired(expiry, now: sentAt))
        XCTAssertTrue(ExpiryRule.isExpired(expiry, now: expiry))
        XCTAssertTrue(ExpiryRule.isExpired(expiry, now: expiry.addingTimeInterval(1)))
        XCTAssertFalse(ExpiryRule.isExpired(nil, now: expiry))
    }
}

/// MSGR-5.3-IOS: the Timer artboard's options, labels, custom bounds, backup rule and system-row text.
final class DisappearingTimerTests: XCTestCase {
    func testNineOptionsInTheArtboardsOrderAndLabels() {
        XCTAssertEqual(
            DisappearingTimer.options.map(\.label),
            ["Off", "30 seconds", "5 minutes", "1 hour", "8 hours", "1 day", "1 week", "4 weeks", "Custom time"]
        )
        XCTAssertEqual(DisappearingTimer.presets, [0, 30, 300, 3600, 28800, 86400, 604_800, 2_419_200])
    }

    func testCustomBoundsAreOneSecondToFourWeeks() {
        XCTAssertEqual(DisappearingTimer.customRange.lowerBound, 1)
        XCTAssertEqual(DisappearingTimer.customRange.upperBound, 2_419_200)
    }

    func testCustomLabelsUseTheLargestEvenUnit() {
        XCTAssertEqual(DisappearingTimer.label(seconds: 1), "1 second")
        XCTAssertEqual(DisappearingTimer.label(seconds: 90), "90 seconds")
        XCTAssertEqual(DisappearingTimer.label(seconds: 120), "2 minutes")
        XCTAssertEqual(DisappearingTimer.label(seconds: 7200), "2 hours")
        XCTAssertEqual(DisappearingTimer.label(seconds: 172_800), "2 days")
        XCTAssertEqual(DisappearingTimer.label(seconds: nil), "Off")
        XCTAssertEqual(DisappearingTimer.label(seconds: 9_999_999), "4 weeks", "capped at the 4-week maximum")
    }

    func testOptionForAStoredTimer() {
        XCTAssertEqual(DisappearingTimer.option(for: nil), .preset(0))
        XCTAssertEqual(DisappearingTimer.option(for: 604_800), .preset(604_800))
        XCTAssertEqual(DisappearingTimer.option(for: 90), .custom)
    }

    func testBackupExclusionIsUnderOneDay() {
        XCTAssertTrue(DisappearingTimer.excludesFromBackup(timerSeconds: 300))
        XCTAssertTrue(DisappearingTimer.excludesFromBackup(timerSeconds: 86399))
        XCTAssertFalse(DisappearingTimer.excludesFromBackup(timerSeconds: 86400))
        XCTAssertFalse(DisappearingTimer.excludesFromBackup(timerSeconds: 604_800))
        XCTAssertFalse(DisappearingTimer.excludesFromBackup(timerSeconds: 0))
        XCTAssertFalse(DisappearingTimer.excludesFromBackup(timerSeconds: nil))
    }

    func testSystemRowText() {
        XCTAssertEqual(
            DisappearingTimer.localChangeText(seconds: 604_800),
            "You set disappearing messages to 1 week"
        )
        XCTAssertEqual(DisappearingTimer.localChangeText(seconds: 0), "You turned off disappearing messages")
        XCTAssertEqual(
            DisappearingTimer.remoteChangeText(name: "Maya", seconds: 30),
            "Maya set disappearing messages to 30 seconds"
        )
        XCTAssertEqual(
            DisappearingTimer.remoteChangeText(name: "Maya", seconds: nil),
            "Maya turned off disappearing messages"
        )
    }

    func testHeaderSubtitle() {
        XCTAssertEqual(DisappearingTimer.subtitle(seconds: 604_800), "Disappears after 1 week")
        XCTAssertEqual(DisappearingTimer.subtitle(seconds: 0), "")
        XCTAssertEqual(DisappearingTimer.subtitle(seconds: nil), "")
    }
}
