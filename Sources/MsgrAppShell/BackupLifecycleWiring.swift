import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage

/// Turn off (MSGR-9.7-IOS) over MsgrProtocol's `BackupDisabler` on the one shared database, the Keychain and an
/// UNauthenticated client: settle every running backup through `BackupRunGate.shared` (the gate Back up now and the
/// scheduled task run under), `DELETE /backups`, and only then store Off and delete the derived keys. This shell only
/// maps the payload-free failures.
struct LiveBackupLifecycle: BackupLifecycleManaging {
    let database: LaunchDatabase
    let keychain: any KeychainStoring
    let client: MsgrClient
    var gate: BackupRunGate = .shared
    var now: BackupRequestSigner.Clock = BackupRequestSigner.systemClock

    func turnOff() async throws(BackupOffError) {
        let opened: MsgrDatabase
        do {
            opened = try database.database()
        } catch {
            throw .notDeleted
        }
        do throws(BackupDisableFailure) {
            try await BackupDisabler(database: opened, keychain: keychain, client: client, gate: gate, now: now)
                .turnOff()
        } catch .cleanupIncomplete {
            throw .cleanupIncomplete
        } catch {
            throw .notDeleted
        }
        await BackupSetupModel.configurationChanged()
    }
}

/// The Privacy row's `GET /backups/info` (MSGR-9.7-IOS), signed with the stored keys and no device credential:
/// the server-verified `archiveUpdatedAt`, nil without keys, without an archive or on any failure.
struct LiveBackupInfo: BackupInfoReading {
    let keychain: any KeychainStoring
    let client: MsgrClient

    func lastVerifiedBackup() async -> Date? {
        guard let keys = try? BackupEnroller.storedKeys(in: keychain),
              let info = try? await client.backupInfo(signer: BackupRequestSigner(keys: keys))
        else { return nil }
        return info.archiveUpdatedDate
    }
}

extension AppEnvironment {
    /// Turn off's model for the configured Secure backups screen.
    @MainActor
    func makeBackupOff(backupClient: MsgrClient? = nil) -> BackupOffModel {
        BackupOffModel(lifecycle: LiveBackupLifecycle(
            database: database, keychain: keychain, client: backupClient ?? backupAPI ?? MsgrClient(baseURL: baseURL)
        ))
    }

    /// The Privacy row's backup-info reader.
    func makeBackupInfo() -> any BackupInfoReading {
        LiveBackupInfo(keychain: keychain, client: backupAPI ?? MsgrClient(baseURL: baseURL))
    }
}
