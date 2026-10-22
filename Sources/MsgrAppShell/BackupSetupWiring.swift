import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage

/// Builds one secure-backup setup flow (MSGR-9.3-IOS) per push of the Secure backups row.
typealias SecureBackupsFactory = @MainActor () -> BackupSetupModel

/// Secure-backup enrollment (MSGR-9.3-IOS) over MsgrProtocol's `BackupEnroller`: derive the keys from the confirmed
/// recovery key, `PUT /backups/auth` (no device credential — a backup belongs to the recovery key, not the account),
/// write `backupId` / `backupAuthKey` / `backupArchiveKey` to the Keychain only after a 2xx, then store the tier intent
/// and `pendingFirstBackup` on the encrypted preferences row. If that last write fails the three Keychain items are
/// deleted again, so a setup that reports failure leaves nothing that reads as enabled. The Settings feature sees only
/// the recovery key it showed and a payload-free error; this shell never touches a derived key.
struct LiveBackupEnrolling: BackupEnrolling {
    let database: LaunchDatabase
    let keychain: any KeychainStoring
    let client: MsgrClient

    func enroll(_ key: RecoveryKey, tier: BackupTier) async throws(BackupEnrollError) {
        let preferences: PreferencesStore
        do {
            preferences = try PreferencesStore(database: database.database())
        } catch {
            throw .failed
        }
        do throws(BackupEnrollmentFailure) {
            try await BackupEnroller(client: client, keychain: keychain).enroll(key) {
                try preferences.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: tier))
            }
        } catch {
            throw .failed
        }
        await BackupSetupModel.configurationChanged()
    }
}

extension AppEnvironment {
    #if DEBUG
        /// `-msgr-ui-test-backups ready|fail` (MSGR-9.3-IOS): the setup flow over `PrivacySettingsFixture`'s recovery
        /// key and groups and its scripted backup service — `fail` refuses every enrollment. No server, no Keychain.
        static let uiTestBackupsArgument = "-msgr-ui-test-backups"

        static func uiTestBackupsFails(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard let index = arguments.firstIndex(of: uiTestBackupsArgument), arguments.indices.contains(index + 1)
            else { return false }
            return arguments[index + 1] == "fail"
        }
    #endif

    /// The stored secure-backup state for the Privacy row: Off when the store cannot be read (never On), and Off when
    /// the Keychain no longer holds the derived keys the state depends on (a restored database without its
    /// ThisDeviceOnly items cannot back anything up).
    func storedBackupState() -> BackupState {
        Self.storedBackupState(database: database, keychain: keychain)
    }

    static func storedBackupState(database: LaunchDatabase, keychain: any KeychainStoring) -> BackupState {
        guard let state = try? PreferencesStore(database: database.database()).readBackupSetup().state,
              state != .off,
              (try? BackupEnroller.storedKeys(in: keychain)) != nil
        else { return .off }
        return state
    }

    /// Positive setup authority, separate from the Privacy row's conservative display fallback.
    func backupSetupAvailability() -> BackupSetupAvailability {
        guard let state = try? PreferencesStore(database: database.database()).readBackupSetup().state else {
            return .unavailable
        }
        switch BackupEnroller.setupKeyState(in: keychain) {
        case .empty: return state == .off ? .unconfigured : .unavailable
        case .pending: return state == .on ? .unavailable : .unconfigured
        case .configured: return state == .off ? .unavailable : .configured(state)
        case .unavailable: return .unavailable
        }
    }

    /// Secure-backup setup's model (MSGR-9.3-IOS): enrollment through `LiveBackupEnrolling` over an UNauthenticated
    /// `MsgrClient` and the real Keychain, Copy through the local-only 60 s pasteboard, Print through the system print
    /// panel, and success reported to `privacy`'s Secure backups row as `.pendingFirstBackup`. A DEBUG UI-test launch
    /// shows the fixture key and asks for the fixture's groups, and never reaches a server or the Keychain.
    @MainActor
    func makeBackupSetup(privacy: PrivacySettingsModel) -> BackupSetupModel {
        let onStateChanged: @MainActor (BackupState) -> Void = { [weak privacy] state in
            privacy?.setBackupState(state)
        }
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return BackupSetupModel(
                    enroller: PrivacySettingsFixture.BackupService(fails: Self.uiTestBackupsFails()),
                    pasteboard: Self.recoveryKeyPasteboard(),
                    printer: Self.recoveryKeyPrinter(),
                    makeKey: { PrivacySettingsFixture.recoveryKey },
                    pickGroups: { PrivacySettingsFixture.confirmationGroups },
                    onStateChanged: onStateChanged
                )
            }
        #endif
        return BackupSetupModel(
            enroller: LiveBackupEnrolling(database: database, keychain: keychain, client: MsgrClient(baseURL: baseURL)),
            pasteboard: Self.recoveryKeyPasteboard(),
            printer: Self.recoveryKeyPrinter(),
            readState: { backupSetupAvailability() },
            onStateChanged: onStateChanged
        )
    }

    private static func recoveryKeyPasteboard() -> any RecoveryKeyPasteboard {
        #if canImport(UIKit)
            SystemRecoveryKeyPasteboard()
        #else
            NoRecoveryKeyPasteboard()
        #endif
    }

    private static func recoveryKeyPrinter() -> any RecoveryKeyPrinting {
        #if os(iOS)
            SystemRecoveryKeyPrinter()
        #else
            NoRecoveryKeyPrinter()
        #endif
    }
}

#if !canImport(UIKit)
    /// Where there is no UIPasteboard (macOS `swift build`) Copy does nothing: the key never reaches a pasteboard
    /// without the expiry and local-only options.
    private struct NoRecoveryKeyPasteboard: RecoveryKeyPasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }
#endif
