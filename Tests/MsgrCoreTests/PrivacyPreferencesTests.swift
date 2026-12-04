import MsgrCore
import XCTest

/// MSGR-4.8-IOS: the Privacy screen's preferences. Every default is pinned on its own, so a changed default is a
/// visible test change, and the registration lock is only ever a Bool (the PIN is not representable).
final class PrivacyPreferencesTests: XCTestCase {
    func testDefaultsMatchTheArtboardWithAppLockOff() {
        let defaults = PrivacyPreferences.defaults
        XCTAssertTrue(defaults.readReceipts)
        XCTAssertTrue(defaults.typingIndicators)
        XCTAssertTrue(defaults.stories)
        XCTAssertEqual(defaults.numberVisibility, .nobody)
        XCTAssertFalse(defaults.appLock, "a fresh install must never lock")
        XCTAssertTrue(defaults.blockScreenshots, "screenshots are blocked unless the user turns it off")
        XCTAssertFalse(defaults.alwaysRelayCalls)
        XCTAssertFalse(defaults.registrationLockOn)
        XCTAssertEqual(defaults.findByNumber, .everyone, "the server's own default (MSGR-2.3-SERVER migration 0001)")
        XCTAssertEqual(defaults.defaultTimerSeconds, 0, "new chats start with disappearing messages Off")
    }

    /// MSGR-5.13-IOS: Generate preview is offered by default (the tap itself is the consent) and is its own switch.
    func testLinkPreviewsDefaultOnAndIndependent() {
        XCTAssertTrue(PrivacyPreferences.defaults.linkPreviews)
        XCTAssertTrue(PrivacyPreferences(readReceipts: false, typingIndicators: false).linkPreviews)
        var prefs = PrivacyPreferences.defaults
        prefs.linkPreviews = false
        XCTAssertNotEqual(prefs, .defaults)
        XCTAssertEqual(prefs.readReceipts, PrivacyPreferences.defaults.readReceipts)
    }

    func testDefaultTimerIsIndependentOfTheSwitches() {
        var prefs = PrivacyPreferences.defaults
        prefs.defaultTimerSeconds = 604_800
        XCTAssertNotEqual(prefs, .defaults)
        XCTAssertEqual(PrivacyPreferences(readReceipts: true, typingIndicators: true).defaultTimerSeconds, 0)
    }

    func testTheTwoSwitchInitKeepsTheOtherDefaults() {
        let off = PrivacyPreferences(readReceipts: false, typingIndicators: true)
        XCTAssertNotEqual(off, .defaults)
        XCTAssertFalse(off.readReceipts)
        XCTAssertTrue(off.typingIndicators)
        var expected = PrivacyPreferences.defaults
        expected.readReceipts = false
        XCTAssertEqual(off, expected)
    }

    func testEachFieldIsIndependent() {
        var prefs = PrivacyPreferences.defaults
        prefs.appLock = true
        XCTAssertNotEqual(prefs, .defaults)
        prefs.appLock = false
        prefs.blockScreenshots = false
        XCTAssertNotEqual(prefs, .defaults)
        prefs.blockScreenshots = true
        prefs.numberVisibility = .everyone
        XCTAssertNotEqual(prefs, .defaults)
    }

    func testNumberVisibilityLabelsAndStoredValues() {
        XCTAssertEqual(NumberVisibility.allCases, [.nobody, .myContacts, .everyone])
        XCTAssertEqual(NumberVisibility.allCases.map(\.displayName), ["Nobody", "My contacts", "Everyone"])
        XCTAssertEqual(NumberVisibility.allCases.map(\.rawValue), ["nobody", "myContacts", "everyone"])
    }

    func testFindByNumberLabelsStoredValuesAndWireFlag() {
        XCTAssertEqual(FindByNumber.allCases, [.everyone, .nobody])
        XCTAssertEqual(FindByNumber.allCases.map(\.displayName), ["Everyone", "Nobody"])
        XCTAssertEqual(FindByNumber.allCases.map(\.rawValue), ["everyone", "nobody"])
        XCTAssertTrue(FindByNumber.everyone.isDiscoverable)
        XCTAssertFalse(FindByNumber.nobody.isDiscoverable)
        var prefs = PrivacyPreferences.defaults
        prefs.findByNumber = .nobody
        XCTAssertNotEqual(prefs, .defaults)
        XCTAssertEqual(prefs.numberVisibility, PrivacyPreferences.defaults.numberVisibility, "the two are separate")
    }

    func testEverySensitiveScreenTheTicketNamesIsRegistered() {
        XCTAssertEqual(
            SensitiveScreen.allCases,
            [
                .conversation, .chatList, .usernameQR, .deviceLinking, .recoveryKey, .call, .storyViewer,
                .storyComposer,
                // MSGR-31.2-IOS: the camera viewfinder and its review of an unsent capture.
                .camera, .cameraReview,
            ]
        )
    }
}
