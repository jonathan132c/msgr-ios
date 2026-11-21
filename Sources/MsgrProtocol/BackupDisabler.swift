import Foundation
import MsgrAPI
import MsgrCore
import MsgrSecurity
import MsgrStorage

/// Why Turn off did not finish (MSGR-9.7-IOS). Payload-free: no key, no server answer.
public enum BackupDisableFailure: Error, Equatable, Sendable {
    /// The stored backup was NOT deleted (no network, a server error, unreadable keys, or setup / a tier change in
    /// flight): the keys and the preferences are exactly as they were, and backups stay on.
    case notDeleted
    /// The server deleted the backup, but this phone could not finish clearing its state; running Turn off again
    /// completes it (a deleted backup answers 404, which counts as deleted).
    case cleanupIncomplete
}

/// Turn off for secure backups (MSGR-9.7-IOS), in a strict order so a late upload can never recreate the deleted
/// backup and a failure never reads as deleted:
/// 1. `BackupRunGate.stop()`: new runs are refused, an in-flight run (Back up now or the scheduled task) is cancelled,
///    and this waits until it has ENDED (it neither PUTs again nor records success after this point).
/// 2. `DELETE /backups`, signed with the stored keys (no device credential). 2xx — or 404, the server no longer has
///    it — is deleted; anything else is `.notDeleted` and nothing local changes.
/// 3. Only then: `backup_state` Off (intent and active tier cleared), and the three derived Keychain items deleted.
/// The gate is resumed on every exit, so a failed Turn off leaves scheduled backups running as before.
public struct BackupDisabler: Sendable {
    private let database: MsgrDatabase
    private let keychain: any KeychainStoring
    private let client: MsgrClient
    private let gate: BackupRunGate
    private let now: BackupRequestSigner.Clock

    /// `client` needs no credential (backup routes never carry one).
    public init(
        database: MsgrDatabase,
        keychain: any KeychainStoring,
        client: MsgrClient,
        gate: BackupRunGate = .shared,
        now: @escaping BackupRequestSigner.Clock = BackupRequestSigner.systemClock
    ) {
        self.database = database
        self.keychain = keychain
        self.client = client
        self.gate = gate
        self.now = now
    }

    public func turnOff() async throws(BackupDisableFailure) {
        // MSGR-11.169-IOS (review nit, declined): `stop()` covers only this process's runs, not an archive PUT
        // an earlier process left on the background session. Cancelling those would mean tagging backup PUTs on
        // the shared `com.jonathanecole.msgr.attachments` session (it also carries message attachments, so a
        // blanket cancel is wrong) behind a new cross-module seam: a `BackupUploadCancelling` on
        // `AttachmentObjectTransport`, wired in BackupLifecycleWiring.swift, over taskDescription-tagged PUTs.
        // The harm is already bounded: On and `backup_last_success_at` are recorded only by the run that saw
        // the PUT's 2xx (that process is gone), and `DELETE /backups` below removes the server's record, so a
        // stray PUT that still lands leaves an orphaned object, never a re-created backup.
        await gate.stop()
        defer { gate.resume() }
        // Enrollment and tier changes cannot run under the deletion.
        guard BackupOperationOwnership.acquire() else { throw .notDeleted }
        defer { BackupOperationOwnership.release() }
        let stored: BackupKeys?
        do {
            stored = try BackupEnroller.storedKeys(in: keychain)
        } catch {
            throw .notDeleted
        }
        guard let keys = stored else {
            // Off is stored only after the server deleted the backup, so a stored Off without a full key set is an
            // earlier Turn off whose Keychain cleanup stopped part-way: finish it instead of reporting "still on".
            guard Self.storedOff(in: database) else { throw .notDeleted }
            guard Self.deleteDerivedKeys(in: keychain) else { throw .cleanupIncomplete }
            return
        }
        do throws(MsgrAPIError) {
            try await client.deleteBackup(signer: BackupRequestSigner(keys: keys, now: now))
        } catch .http(status: 404, body: _) {
            // Already gone (an earlier Turn off whose cleanup did not finish, or the server's expiry).
        } catch {
            throw .notDeleted
        }
        do {
            try PreferencesStore(database: database).writeBackupSetup(
                StoredBackupSetup(state: .off, tierIntent: nil, activeTier: nil)
            )
        } catch {
            throw .cleanupIncomplete
        }
        guard Self.deleteDerivedKeys(in: keychain) else { throw .cleanupIncomplete }
    }

    /// Finishes an earlier Turn off whose Keychain cleanup did not complete: with `backup_state` Off (stored only after
    /// the server deleted the backup), every derived key still in the Keychain is deleted. Nothing is sent. False when
    /// an enrollment or run holds the backup keys, or an item could not be deleted (the next call tries again).
    @discardableResult
    public static func finishInterruptedCleanup(database: MsgrDatabase, keychain: any KeychainStoring) -> Bool {
        guard BackupOperationOwnership.acquire() else { return false }
        defer { BackupOperationOwnership.release() }
        guard storedOff(in: database) else { return true }
        return deleteDerivedKeys(in: keychain)
    }

    private static func storedOff(in database: MsgrDatabase) -> Bool {
        (try? PreferencesStore(database: database).readBackupSetup().state) == .off
    }

    /// Deletes every derived key, attempting each one even after another failed (an absent item counts as deleted).
    private static func deleteDerivedKeys(in keychain: any KeychainStoring) -> Bool {
        var deletedAll = true
        for item in BackupEnroller.items {
            do {
                try keychain.delete(item)
            } catch {
                deletedAll = false
            }
        }
        return deletedAll
    }
}
