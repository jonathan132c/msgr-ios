import MsgrDesign
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-23.3-IOS: the Stories footer's size and colour come from PrivacySettingsStyle, which maps only to tokens.
final class PrivacySettingsStyleTests: XCTestCase {
    func testTheRowFooterIsTheMutedCaption() {
        XCTAssertEqual(PrivacySettingsStyle.footerSize, MsgrMetric.captionSize)
        XCTAssertEqual(PrivacySettingsStyle.footerForeground, MsgrColor.muted)
    }
}
