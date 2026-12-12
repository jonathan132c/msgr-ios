import Foundation
import Observation

/// What a linked device can know of the phone's secure-backup state. Only `.unknown` exists today: the phone's backup
/// state is never sent to a linked device (docs/linked-account-state.md lists it under "Never an event"; every
/// `/v1/backups` route but `PUT /auth` is signed with the backup key, which never leaves the phone), so a real On / Off
/// is a cross-repo contract change. The iPad's own stored backup state is always Off and would only mislead.
public enum PhoneBackupStatus: Equatable, Sendable {
    case unknown
}

/// An action the read-only Secure backups screen could offer. Deliberately has no case: setting up a recovery key,
/// copying or printing it, backing up now, turning backups off and restoring are all things only the phone does.
public enum LinkedBackupAction: Equatable, Sendable {}

/// MSGR-32.15-IOS: the Secure backups screen of a linked device — the phone's status, read-only.
///
/// Invariants:
/// - It is built from a `PhoneBackupStatus` value alone. It holds no `BackupEnrolling`, pasteboard, printer, runner,
///   disabler or restorer, so no recovery-key setup, copy, print, backup or restore action exists by construction
///   (`actions` is always empty and `LinkedBackupAction` has no case).
/// - It never shows, derives or logs a recovery key; it is not a `.recoveryKey` sensitive screen.
@MainActor
@Observable
public final class LinkedBackupStatusModel {
    public let status: PhoneBackupStatus

    public init(status: PhoneBackupStatus) {
        self.status = status
    }

    /// The screen's title.
    public let title = "Secure backups"

    /// The status line: what a linked device honestly knows.
    public var statusText: String {
        switch status {
        case .unknown: SettingsRowBuilder.linkedBackupsValue
        }
    }

    /// The explanation under the status.
    public var detailText: String {
        "Secure backups and your recovery key are set up and managed on your phone. This iPad can't change them."
    }

    /// Always true: nothing on this screen changes a backup.
    public var isReadOnly: Bool {
        true
    }

    /// Always empty (`LinkedBackupAction` has no case).
    public var actions: [LinkedBackupAction] {
        []
    }
}
