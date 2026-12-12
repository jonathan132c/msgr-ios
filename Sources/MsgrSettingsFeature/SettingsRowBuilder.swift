import Foundation
import MsgrCore

/// MSGR-32.15-IOS: the SINGLE owner of the account-mode gate on the Settings screens. The Privacy list, the Secure
/// backups screen and the Linked devices screen all read `SettingsAccountMode` through here, so a later linked-device
/// only row (such as "Unlink this iPad") adds a case to `PhoneOnlyControl` or a surface and reuses the same gate.
///
/// Invariants:
/// - Visibility follows the account mode and NOTHING else: no function here takes a size class, so a regular-width
///   iPhone Duo keeps every phone control and a compact linked iPad still hides them.
/// - `allows(_:in:)` is the one place that says whether a control exists in a mode; `sections` and both surface
///   functions are derived from it, never from a second condition.
/// - `mode` has no default anywhere: a caller that forgot to pass it would silently stay `.phone`.
public enum SettingsRowBuilder {
    /// An account-level control only the phone holds. Change number and Delete account are drawn as rows of the
    /// Privacy screen's Account section (`accountControlRows`); neither has a screen yet, so both rows are inert.
    public enum PhoneOnlyControl: CaseIterable, Equatable, Sendable {
        case registrationLock
        case changeNumber
        case deleteAccount
        case recoveryKeySetup
        case recoveryKeyRestore
    }

    /// What the Secure backups row opens.
    public enum SecureBackupsSurface: Equatable, Sendable {
        /// MSGR-9.3-IOS's recovery-key setup (and Back up now, Turn off): the phone.
        case recoveryKeySetup
        /// The phone's status, read-only, with no setup or restore action: a linked device.
        case phoneStatusReadOnly
    }

    /// What the Linked devices row opens.
    public enum LinkedDevicesSurface: Equatable, Sendable {
        /// The account's device list, with Link new device and Unlink: the phone.
        case accountDevices
        /// Only this device's own link status: a linked device, identified by its own device id.
        case thisDevice(id: Int)
    }

    /// The row's value on a linked device's Secure backups row.
    public static let linkedBackupsValue = "Managed on your phone"
    /// The row's value on a linked device's Linked devices row.
    public static let linkedDevicesValue = "This iPad"

    /// Whether `control` exists in `mode`: the phone has all of them, a linked device none.
    public static func allows(_ control: PhoneOnlyControl, in mode: SettingsAccountMode) -> Bool {
        switch mode {
        case .phone: true
        case .linkedDevice: false
        }
    }

    /// The phone-only controls present in `mode`, in declaration order.
    public static func phoneOnlyControls(in mode: SettingsAccountMode) -> [PhoneOnlyControl] {
        PhoneOnlyControl.allCases.filter { allows($0, in: mode) }
    }

    /// A phone-only account row with no screen yet, drawn after the Account section's rows. Deliberately NOT a
    /// `PrivacyRowKind`: `PrivacyRowPresenter` keeps its fourteen rows, and these exist only where the gate allows
    /// them.
    public struct AccountControlRow: Identifiable, Equatable, Sendable {
        /// The section these rows follow (`PrivacySection.id`).
        public static let followsSection = "account"

        public let control: PhoneOnlyControl
        public let label: String
        /// `privacy-row-<kebab>`, as every Privacy row.
        public let accessibilityIdentifier: String

        public var id: String {
            accessibilityIdentifier
        }
    }

    /// The Change number and Delete account rows `mode` draws, in that order: both on the phone, none on a linked
    /// device. Derived from `allows`, never from a second condition.
    public static func accountControlRows(in mode: SettingsAccountMode) -> [AccountControlRow] {
        [
            AccountControlRow(
                control: .changeNumber, label: "Change number", accessibilityIdentifier: "privacy-row-change-number"
            ),
            AccountControlRow(
                control: .deleteAccount, label: "Delete account", accessibilityIdentifier: "privacy-row-delete-account"
            ),
        ].filter { allows($0.control, in: mode) }
    }

    /// The screen Secure backups opens in `mode`.
    public static func secureBackupsSurface(in mode: SettingsAccountMode) -> SecureBackupsSurface {
        allows(.recoveryKeySetup, in: mode) ? .recoveryKeySetup : .phoneStatusReadOnly
    }

    /// The screen Linked devices opens in `mode`; `ownDeviceId` is this device's id from its stored credential.
    public static func linkedDevicesSurface(in mode: SettingsAccountMode, ownDeviceId: Int) -> LinkedDevicesSurface {
        switch mode {
        case .phone: .accountDevices
        case .linkedDevice: .thisDevice(id: ownDeviceId)
        }
    }

    /// The Settings split list's trailing text for the Linked devices page: the phone's device count, or nothing on a
    /// linked device (it shows no account device count; its own-status screen keeps only its own entry of the list).
    public static func linkedDevicesMeta(in mode: SettingsAccountMode, count: Int?) -> String {
        readsAccountDeviceCount(in: mode) ? count.map(String.init) ?? "" : ""
    }

    /// Whether the Privacy screen reads the account's device count (`GET /devices`) for its Linked devices row: only
    /// where that row shows it, so a linked device sends no request whose answer nothing displays.
    public static func readsAccountDeviceCount(in mode: SettingsAccountMode) -> Bool {
        switch linkedDevicesSurface(in: mode, ownDeviceId: 0) {
        case .accountDevices: true
        case .thisDevice: false
        }
    }

    /// The Privacy screen's sections for `mode`: `PrivacyRowPresenter`'s rows with every row whose control the gate
    /// refuses dropped, and — on a linked device — the Secure backups and Linked devices rows reading what their
    /// read-only screens show instead of the phone's state.
    public static func sections(
        preferences: PrivacyPreferences,
        account: AccountSummary,
        mode: SettingsAccountMode,
        hasDiscoverabilityChoice: Bool = true,
        backupLastVerified: Date? = nil,
        now: Date = Date()
    ) -> [PrivacySection] {
        PrivacyRowPresenter.sections(
            preferences: preferences,
            account: account,
            hasDiscoverabilityChoice: hasDiscoverabilityChoice,
            backupLastVerified: backupLastVerified,
            now: now
        )
        .map { section in
            PrivacySection(
                id: section.id,
                title: section.title,
                rows: section.rows.compactMap { adapt($0, to: mode) }
            )
        }
    }

    /// `row` as `mode` shows it, or nil when its control does not exist there.
    private static func adapt(_ row: PrivacyRow, to mode: SettingsAccountMode) -> PrivacyRow? {
        switch row.kind {
        case .registrationLock:
            return allows(.registrationLock, in: mode) ? row : nil
        case .secureBackups:
            guard secureBackupsSurface(in: mode) == .phoneStatusReadOnly else { return row }
            return valueRow(row, linkedBackupsValue)
        case .linkedDevices:
            guard case .thisDevice = linkedDevicesSurface(in: mode, ownDeviceId: 0) else { return row }
            return valueRow(row, linkedDevicesValue)
        default:
            return row
        }
    }

    private static func valueRow(_ row: PrivacyRow, _ value: String) -> PrivacyRow {
        PrivacyRow(
            kind: row.kind,
            label: row.label,
            content: .value(value, isUsername: false),
            showsChevron: true,
            isInteractive: true
        )
    }
}
