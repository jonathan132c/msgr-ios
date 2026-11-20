import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrStorage

extension AppEnvironment {
    /// The production `LiveBackupRunning` for `localAci`'s account — the one construction Back up now
    /// (`makeBackupNow`) and the scheduled task (`makeBackupTaskHandler`) both use.
    func makeBackupRunning(
        localAci: String, credential: DeviceCredential? = nil, backupClient: MsgrClient? = nil
    ) -> LiveBackupRunning {
        LiveBackupRunning(
            database: database,
            keychain: keychain,
            client: backupClient ?? backupAPI ?? MsgrClient(baseURL: baseURL),
            transport: attachmentTransport,
            localAci: localAci,
            workDirectory: LiveBackupRunning.defaultWorkDirectory,
            attachments: attachmentStore,
            attachmentClient: credential.map { MsgrClient(baseURL: baseURL, credential: $0) }
        )
    }

    /// The `app.msgr.backup` handler for the registered account, or nil before registration (a UI-test launch never
    /// registers the task). Resolved when the task fires — no screen exists then — from the stored credential.
    @MainActor
    func makeBackupTaskHandler(submit: @escaping @Sendable (BackupSchedule.Request) -> Void) -> BackupTaskHandler? {
        guard case let .registered(credential) = launchState() else { return nil }
        return BackupTaskHandler(
            running: makeBackupRunning(localAci: credential.aci, credential: credential),
            readPath: { await BackupPathReader.current() },
            submit: submit
        )
    }
}

/// The ONE production backup coordinator construction (MSGR-9.7-IOS), shared by Back up now (`runBackup`) and the
/// launch-registered `app.msgr.backup` task (`BackupTaskHandler`), so a scheduled run reaches exactly the free / paid
/// coordinator a manual one does: `BackupRunner` over the shared database, the Keychain's derived keys, the
/// unauthenticated backup client, the process's object transport, and — always — the paid media provider, so the
/// runner re-derives the tier from the stored preferences and a paid tier uploads its media (it can never become a
/// free archive, or a successful no-op, for want of a provider). Both callers share the runner's process-wide
/// single-flight (`.busy`) and `BackupRunGate.shared`.
extension LiveBackupRunning {
    /// The coordinator for one run over the already-opened `database`.
    func makeRunner(database opened: MsgrDatabase) -> BackupRunner {
        BackupRunner(
            database: opened,
            keychain: keychain,
            client: client,
            transport: transport,
            localAci: localAci,
            workDirectory: workDirectory,
            now: now,
            paidProvider: BackupPaidMediaProvider(
                database: opened, attachments: attachments, client: client, attachmentClient: attachmentClient,
                transport: transport, now: now
            )
        )
    }

    /// One coordinator run; returns the recorded success time (ms). An unopenable store is `.storeUnavailable`.
    func runCoordinator() async throws(BackupRunFailure) -> Int64 {
        let opened: MsgrDatabase
        do {
            opened = try database.database()
        } catch {
            throw .storeUnavailable
        }
        return try await makeRunner(database: opened).run()
    }

    /// The recorded last success in ms, nil before the first one; throws when the store cannot be read (a scheduled
    /// run then reports failure instead of guessing the backup's age).
    func recordedLastSuccess() throws(BackupRunFailure) -> Int64? {
        do {
            return try PreferencesStore(database: database.database()).readBackupLastSuccess()
        } catch {
            throw .storeUnavailable
        }
    }
}
