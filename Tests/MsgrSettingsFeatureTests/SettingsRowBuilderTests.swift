import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-32.15-IOS AC1 + AC3: the settings row builder is the one owner of the account-mode gate. A linked device has no
/// registration lock, change number or delete account row and no recovery-key setup or restore; the phone keeps every
/// one. The size-class half of AC3 is proven on the hosted Privacy list (LinkedSettingsSizeClassTests).
final class SettingsRowBuilderTests: XCTestCase {
    /// The registration lock ON, so the row would be present were it not gated.
    private var preferences: PrivacyPreferences {
        var preferences = PrivacyPreferences.defaults
        preferences.registrationLockOn = true
        return preferences
    }

    private func rows(_ mode: SettingsAccountMode) -> [PrivacyRow] {
        SettingsRowBuilder.sections(preferences: preferences, account: .unknown, mode: mode).flatMap(\.rows)
    }

    func testLinkedModeSettingsListHasNoRegistrationLockRow() {
        let linked = rows(.linkedDevice)
        XCTAssertFalse(linked.contains { $0.kind == .registrationLock }, "a linked iPad lists the registration lock")
        XCTAssertFalse(SettingsRowBuilder.allows(.registrationLock, in: .linkedDevice))
        XCTAssertEqual(
            SettingsRowBuilder.sections(preferences: preferences, account: .unknown, mode: .linkedDevice)
                .first { $0.id == "account" }?.rows.map(\.kind),
            [.linkedDevices, .secureBackups]
        )
    }

    /// Change number and Delete account are the Account section's builder-drawn rows: none on a linked device.
    func testLinkedModeHasNoChangeNumberOrDeleteAccountRow() {
        let controls = SettingsRowBuilder.phoneOnlyControls(in: .linkedDevice)
        XCTAssertFalse(controls.contains(.changeNumber))
        XCTAssertFalse(controls.contains(.deleteAccount))
        XCTAssertTrue(controls.isEmpty, "a linked device holds no phone-only control")
        XCTAssertEqual(SettingsRowBuilder.accountControlRows(in: .linkedDevice), [])
        let labels = rows(.linkedDevice).map { $0.label.lowercased() }
        XCTAssertFalse(labels.contains { $0.contains("change number") || $0.contains("delete account") })
    }

    func testPhoneModeListsChangeNumberAndDeleteAccountRows() {
        let rows = SettingsRowBuilder.accountControlRows(in: .phone)
        XCTAssertEqual(rows.map(\.control), [.changeNumber, .deleteAccount])
        XCTAssertEqual(rows.map(\.label), ["Change number", "Delete account"])
        XCTAssertEqual(
            rows.map(\.accessibilityIdentifier), ["privacy-row-change-number", "privacy-row-delete-account"]
        )
        XCTAssertEqual(SettingsRowBuilder.AccountControlRow.followsSection, "account")
        XCTAssertTrue(
            SettingsRowBuilder.sections(preferences: preferences, account: .unknown, mode: .phone)
                .contains { $0.id == SettingsRowBuilder.AccountControlRow.followsSection },
            "the rows follow a section that exists"
        )
    }

    func testLinkedModeSecureBackupsRowOpensPhoneStatusNotRecoveryKeySetup() {
        XCTAssertEqual(SettingsRowBuilder.secureBackupsSurface(in: .linkedDevice), .phoneStatusReadOnly)
        XCTAssertFalse(SettingsRowBuilder.allows(.recoveryKeySetup, in: .linkedDevice))
        XCTAssertFalse(SettingsRowBuilder.allows(.recoveryKeyRestore, in: .linkedDevice))
        let row = rows(.linkedDevice).first { $0.kind == .secureBackups }
        XCTAssertEqual(row?.valueText, "Managed on your phone")
        XCTAssertEqual(row?.showsChevron, true, "the read-only status still opens")
        XCTAssertEqual(row?.isInteractive, true)
    }

    func testLinkedModeLinkedDevicesRowReadsThisIPadAndOpensOwnStatus() {
        XCTAssertEqual(
            SettingsRowBuilder.linkedDevicesSurface(in: .linkedDevice, ownDeviceId: 4), .thisDevice(id: 4)
        )
        XCTAssertEqual(SettingsRowBuilder.linkedDevicesSurface(in: .phone, ownDeviceId: 1), .accountDevices)
        let account = AccountSummary(
            username: nil, linkedDevices: LinkedDeviceCount(linked: 3, limit: 5), backupState: .off
        )
        let linked = SettingsRowBuilder.sections(preferences: preferences, account: account, mode: .linkedDevice)
            .flatMap(\.rows)
        XCTAssertEqual(linked.first { $0.kind == .linkedDevices }?.valueText, "This iPad")
        let phone = SettingsRowBuilder.sections(preferences: preferences, account: account, mode: .phone)
            .flatMap(\.rows)
        XCTAssertEqual(phone.first { $0.kind == .linkedDevices }?.valueText, "3 of 5")
        XCTAssertEqual(SettingsRowBuilder.linkedDevicesMeta(in: .linkedDevice, count: 3), "")
        XCTAssertEqual(SettingsRowBuilder.linkedDevicesMeta(in: .phone, count: 3), "3")
    }

    func testPhoneModeKeepsEveryPhoneOnlyControl() {
        XCTAssertEqual(SettingsRowBuilder.phoneOnlyControls(in: .phone), SettingsRowBuilder.PhoneOnlyControl.allCases)
        XCTAssertEqual(SettingsRowBuilder.secureBackupsSurface(in: .phone), .recoveryKeySetup)
        let phone = SettingsRowBuilder.sections(preferences: preferences, account: .unknown, mode: .phone)
        XCTAssertEqual(
            phone.first { $0.id == "account" }?.rows.map(\.kind),
            [.registrationLock, .linkedDevices, .secureBackups]
        )
        XCTAssertEqual(phone.flatMap(\.rows).map(\.kind), PrivacyRowKind.allCases, "all fourteen rows, in order")
        XCTAssertEqual(phone.flatMap(\.rows).first { $0.kind == .secureBackups }?.valueText, "Off")
    }

    /// Every phone-only control is refused by the mode alone: nothing else (a size class, a count, a preference) enters
    /// `allows`, so each control's answer is a pure function of the mode.
    func testEveryPhoneOnlyControlIsGatedByModeAlone() {
        for control in SettingsRowBuilder.PhoneOnlyControl.allCases {
            XCTAssertTrue(SettingsRowBuilder.allows(control, in: .phone), "\(control) missing on the phone")
            XCTAssertFalse(SettingsRowBuilder.allows(control, in: .linkedDevice), "\(control) present when linked")
        }
    }
}
