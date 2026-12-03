import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-27.12-IOS (Settings): the source audit's dispositions for this module. Every secondary button formerly filled
/// with `surface` / `surface2` is the shared neutral fade while enabled and its former flat token while disabled; the
/// disabled primary buttons, the fields, the cards and the rows keep their flat fills.
final class SettingsNeutralFillAuditTests: XCTestCase {
    func testSecondaryButtonsUseTheNeutralFadeAndStayFlatWhileDisabled() {
        for (role, fill, flat) in [
            ("Linked devices Try again", LinkedDevicesStyle.retryFill, MsgrColor.surface),
            ("Linking scanner Cancel", LinkedDevicesStyle.cancelFill, MsgrColor.surface),
            ("Username reset", UsernameStyle.resetFill, MsgrColor.surface),
            ("Backup key action", BackupSetupStyle.actionFill, MsgrColor.surface2),
            ("Backup turn off", BackupSetupStyle.turnOffFill, MsgrColor.surface2),
        ] {
            XCTAssertEqual(fill.fill(isEnabled: true), .fade(MsgrColor.neutralFade), role)
            XCTAssertEqual(fill.fill(isEnabled: false), .flat(flat), role)
        }
    }

    func testDisabledPrimaryFillsFieldsAndCardsStayFlat() {
        for (name, color, token) in [
            ("Linked devices disabled", LinkedDevicesStyle.disabledFill, MsgrColor.surface2),
            ("Username disabled", UsernameStyle.disabledFill, MsgrColor.surface2),
            ("Username field", UsernameStyle.fieldBackground, MsgrColor.surface),
            ("Backup card", BackupSetupStyle.cardBackground, MsgrColor.surface),
            ("Backup disabled primary", BackupSetupStyle.primaryDisabledFill, MsgrColor.surface2),
            ("Privacy disabled button", PrivacySettingsStyle.disabledButtonFill, MsgrColor.surface2),
        ] {
            XCTAssertEqual(color, token, name)
        }
    }
}
