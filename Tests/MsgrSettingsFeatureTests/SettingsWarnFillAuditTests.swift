import MsgrDesign
@testable import MsgrSettingsFeature
import SwiftUI
import XCTest

/// MSGR-27.8-IOS AC4 (Settings): the source audit's dispositions for this module. The linked device's swipe Unlink was
/// a flat `warn` fill and is now the shared warn fade under `onWarn` (white); the soft warning panels moved to the warn
/// family's tint; every destructive or failure TEXT stays the flat `warn`.
final class SettingsWarnFillAuditTests: XCTestCase {
    func testThePreviouslyFlatDestructiveFillUsesTheWarnFade() {
        XCTAssertEqual(LinkedDevicesStyle.unlinkTint, MsgrColor.warnFade)
        XCTAssertEqual(LinkedDevicesStyle.unlinkText, MsgrColor.onWarn)
    }

    func testSoftWarningPanelsUseTheWarnTint() {
        XCTAssertEqual(UsernameStyle.warningBackground, MsgrColor.warnTint)
        XCTAssertEqual(BackupSetupStyle.ackBackground, MsgrColor.warnTint)
    }

    func testDestructiveAndFailureTextStaysTheFlatWarn() {
        let flat: [(String, Color)] = [
            ("Username warning text", UsernameStyle.warningForeground),
            ("Username delete", UsernameStyle.deleteText),
            ("Username error", UsernameStyle.errorForeground),
            ("Backup ack text", BackupSetupStyle.ackForeground),
            ("Backup turn off", BackupSetupStyle.turnOffForeground),
            ("Backup failure", BackupSetupStyle.failureForeground),
            ("Linked devices failure", LinkedDevicesStyle.failureForeground),
            ("Privacy failure", PrivacySettingsStyle.failureForeground),
        ]
        for (name, color) in flat {
            XCTAssertEqual(color, MsgrColor.warn, name)
        }
    }
}
