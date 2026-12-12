@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.15-IOS AC2: a linked device's Secure backups screen shows the phone's status read-only and offers no
/// recovery-key setup or restore action — by construction, since the model holds no service that could perform one.
@MainActor
final class LinkedBackupStatusModelTests: XCTestCase {
    func testLinkedModeShowsPhoneStatusReadOnly() {
        let model = LinkedBackupStatusModel(status: .unknown)
        XCTAssertTrue(model.isReadOnly)
        XCTAssertEqual(model.statusText, "Managed on your phone")
        XCTAssertEqual(model.statusText, SettingsRowBuilder.linkedBackupsValue, "the row and the screen agree")
        XCTAssertEqual(
            model.detailText,
            "Secure backups and your recovery key are set up and managed on your phone. This iPad can't change them."
        )
        XCTAssertEqual(model.title, "Secure backups")
    }

    func testOffersNoRecoveryKeySetupOrRestoreAction() {
        let model = LinkedBackupStatusModel(status: .unknown)
        XCTAssertTrue(model.actions.isEmpty)
        // `LinkedBackupAction` has no case, so an action cannot be constructed to put in `actions`; and the mode's gate
        // refuses the controls the phone's screen would have offered.
        XCTAssertEqual(SettingsRowBuilder.secureBackupsSurface(in: .linkedDevice), .phoneStatusReadOnly)
        XCTAssertFalse(SettingsRowBuilder.allows(.recoveryKeySetup, in: .linkedDevice))
        XCTAssertFalse(SettingsRowBuilder.allows(.recoveryKeyRestore, in: .linkedDevice))
        let text = [model.statusText, model.detailText, model.title].joined(separator: " ").lowercased()
        XCTAssertFalse(text.contains("turn on"), "a linked device offers no setup")
    }
}
