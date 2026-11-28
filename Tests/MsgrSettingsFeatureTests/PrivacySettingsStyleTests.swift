import MsgrDesign
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-23.3-IOS: the Stories footer's size and colour come from PrivacySettingsStyle, which maps only to tokens.
final class PrivacySettingsStyleTests: XCTestCase {
    func testTheRowFooterIsTheMutedCaption() {
        XCTAssertEqual(PrivacySettingsStyle.footerSize, MsgrMetric.captionSize)
        XCTAssertEqual(PrivacySettingsStyle.footerForeground, MsgrColor.muted)
    }

    /// MSGR-27.7-IOS: Privacy's switch draws the app's ONE track fill, the shared switch style's.
    func testTheSwitchTrackIsTheSharedSwitchTrack() {
        XCTAssertEqual(PrivacySettingsStyle.switchTrack(isOn: true), MsgrAccentSwitchStyle.trackFill(isOn: true))
        XCTAssertEqual(PrivacySettingsStyle.switchTrack(isOn: true), .fade(MsgrColor.accentFade))
        XCTAssertEqual(PrivacySettingsStyle.switchTrack(isOn: false), .flat(MsgrColor.border))
    }
}
