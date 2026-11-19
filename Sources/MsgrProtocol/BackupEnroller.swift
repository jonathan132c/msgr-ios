import Foundation
import MsgrAPI
import MsgrCore
import MsgrSecurity

/// Why secure-backup setup did not complete. Payload-free: no case carries a key, a recovery string or a response body.
public enum BackupEnrollmentFailure: Error, Equatable, Sendable {
    /// The recovery key could not be turned into backup keys.
    case keysUnavailable
    /// The server refused the registration: the backupId is already registered under another key (409) or the body
    /// was refused (400).
    case refused
    /// The request did not reach the server or it answered anything else.
    case network
    /// The derived keys could not be written to the Keychain (nothing was left half-written).
    case keychainUnavailable
}

/// The one transaction of secure-backup setup (MSGR-9.3-IOS): derive `BackupKeys` from the recovery key, register the
/// auth public key with `PUT /backups/auth`, and ONLY after a 2xx write `backupId`, `backupAuthKey` and
/// `backupArchiveKey` to the Keychain (`MsgrKeychain`: WhenUnlockedThisDeviceOnly, non-synchronizable, in the app's
/// own default access group — MSGR-11.86-IOS: these items are not `KeychainItem.isSharedWithExtension`, so unlike the
/// registration items and `dbKey` they were never moved to AfterFirstUnlockThisDeviceOnly or into the group the
/// Notification Service Extension shares).
///
/// Invariants:
/// - A failed derivation or registration writes nothing; a failed Keychain write deletes all three items (all or
///   none), so a half-configured device never reports backups as set up.
/// - The 40-byte recovery key and its written form are never stored or logged: they are used to derive and dropped.
/// - The request carries no device credential (a backup belongs to the recovery key, not the account).
public struct BackupEnroller: Sendable {
    /// Shared across recreated setup models. A pending setup owns the whole registration/storage transaction;
    /// another setup must retry after it finishes, rather than overwrite keys from an out-of-order response.
    private static let enrollment = EnrollmentOwnership()

    private final class EnrollmentOwnership: @unchecked Sendable {
        private let lock = NSLock()
        private var active = false

        func acquire() -> Bool {
            lock.withLock {
                guard !active else { return false }
                active = true
                return true
            }
        }

        func release() {
            lock.withLock { active = false }
        }
    }

    /// The Keychain items one enrollment owns.
    public static let items: [KeychainItem] = [.backupId, .backupAuthKey, .backupArchiveKey]

    private let client: MsgrClient
    private let keychain: any KeychainStoring

    public init(client: MsgrClient, keychain: any KeychainStoring) {
        self.client = client
        self.keychain = keychain
    }

    /// Registers the backup `recoveryKey` derives and stores its keys; returns the derived keys.
    @discardableResult
    public func enroll(
        _ recoveryKey: RecoveryKey,
        persist: @escaping @Sendable () throws -> Void = {}
    ) async throws(BackupEnrollmentFailure) -> BackupKeys {
        try await enroll(recoveryKey, beforeCommit: { _ in persist })
    }

    /// Registration and tier activation share enrollment ownership. Nothing reads as configured until both succeed.
    @discardableResult
    public func enroll(
        _ recoveryKey: RecoveryKey,
        tier: BackupTier,
        persist: @escaping @Sendable (BackupTier) throws -> Void
    ) async throws(BackupEnrollmentFailure) -> BackupKeys {
        try await enroll(recoveryKey, beforeCommit: { keys in
            let granted = try await BackupTierActivator(client: client).activate(tier, keys: keys)
            return { try persist(granted) }
        })
    }

    private func enroll(
        _ recoveryKey: RecoveryKey,
        beforeCommit: @Sendable (BackupKeys) async throws -> (@Sendable () throws -> Void)
    ) async throws(BackupEnrollmentFailure) -> BackupKeys {
        guard BackupOperationOwnership.acquire() else { throw .refused }
        defer { BackupOperationOwnership.release() }
        guard Self.enrollment.acquire() else { throw .refused }
        defer { Self.enrollment.release() }
        let recovering = try prepareKeychain()
        let keys: BackupKeys
        do {
            keys = try BackupKeys(recoveryKey: recoveryKey)
        } catch {
            throw .keysUnavailable
        }
        do throws(MsgrAPIError) {
            try await client.registerBackupAuth(backupId: keys.backupId, publicKey: keys.authPublicKey)
        } catch .http(status: 400, body: _), .http(status: 409, body: _) {
            throw .refused
        } catch {
            throw .network
        }
        guard !Task.isCancelled else { throw .network }
        let commit: @Sendable () throws -> Void
        do {
            commit = try await beforeCommit(keys)
        } catch { throw .network }
        guard !Task.isCancelled else { throw .network }
        try store(keys, persist: commit, recovering: recovering)
        return keys
    }

    /// Changes a configured provider without replacing recovery material; a failed request preserves prior state.
    public func activateTier(
        _ tier: BackupTier,
        persist: @Sendable (BackupTier) throws -> Void
    ) async throws(BackupEnrollmentFailure) -> BackupTier {
        guard BackupOperationOwnership.acquire() else { throw .refused }
        defer { BackupOperationOwnership.release() }
        guard Self.enrollment.acquire() else { throw .refused }
        defer { Self.enrollment.release() }
        let keys: BackupKeys
        do {
            guard let stored = try Self.readStoredKeys(in: keychain) else { throw BackupEnrollmentFailure.refused }
            keys = stored
        } catch { throw .keysUnavailable }
        let granted = try await BackupTierActivator(client: client).activate(tier, keys: keys)
        do { try persist(granted) } catch { throw .keychainUnavailable }
        return granted
    }

    private func prepareKeychain() throws(BackupEnrollmentFailure) -> Bool {
        // Setup does not replace an enrolled backup. Refuse even a partial prior key set, so a failed
        // replacement can never roll back by deleting committed recovery material.
        do {
            let pendingMarker = try keychain.get(.backupEnrollmentPending)
            if let pending = pendingMarker {
                guard pending == Data([1]) else { throw BackupEnrollmentFailure.keychainUnavailable }
                for item in Self.items {
                    try keychain.delete(item)
                }
                // Keep retry authority until enrollment commits, including registration failures.
            }
            for item in Self.items where try keychain.get(item) != nil {
                throw BackupEnrollmentFailure.refused
            }
            return pendingMarker != nil
        } catch let failure as BackupEnrollmentFailure {
            throw failure
        } catch {
            throw .keychainUnavailable
        }
    }

    private func store(
        _ keys: BackupKeys, persist: @Sendable () throws -> Void, recovering: Bool
    ) throws(BackupEnrollmentFailure) {
        var preferencesCommitted = recovering
        do {
            // Write-ahead marker survives interrupted or failed rollback across app launches. It
            // authorizes retry cleanup only for this unfinished setup, never a committed backup.
            try keychain.set(Data([1]), for: .backupEnrollmentPending)
            try keychain.set(keys.backupId, for: .backupId)
            try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
            try keychain.set(keys.archiveKey, for: .backupArchiveKey)
            // The shell's synchronous preferences commit belongs to the same exclusive transaction.
            try persist()
            preferencesCommitted = true
            try keychain.delete(.backupEnrollmentPending)
        } catch {
            rollbackUncommittedItems(removeMarker: !preferencesCommitted)
            throw .keychainUnavailable
        }
    }

    private func rollbackUncommittedItems(removeMarker: Bool) {
        var cleaned = true
        for item in Self.items {
            do {
                try keychain.delete(item)
            } catch {
                cleaned = false
            }
        }
        // A committed preferences row needs this marker to authorize a subsequent setup retry.
        if cleaned, removeMarker {
            try? keychain.delete(.backupEnrollmentPending)
        }
    }

    public enum SetupKeyState: Sendable { case empty, pending, configured, unavailable }

    /// A fail-closed setup inspection under the same ownership as enrollment and readers.
    public static func setupKeyState(in keychain: any KeychainStoring) -> SetupKeyState {
        guard enrollment.acquire() else { return .unavailable }
        defer { enrollment.release() }
        do {
            if let marker = try keychain.get(.backupEnrollmentPending) {
                return marker == Data([1]) ? .pending : .unavailable
            }
            let id = try keychain.get(.backupId)
            let auth = try keychain.get(.backupAuthKey)
            let archive = try keychain.get(.backupArchiveKey)
            if id == nil, auth == nil, archive == nil {
                return .empty
            }
            guard let id, let auth, let archive,
                  (try? BackupKeys(authKeyBytes: auth, archiveKey: archive, backupId: id)) != nil
            else {
                return .unavailable
            }
            return .configured
        } catch { return .unavailable }
    }

    /// The stored backup keys, or nil when this device has none (never enrolled, or a partial write).
    public static func storedKeys(in keychain: any KeychainStoring) throws(BackupKeyError) -> BackupKeys? {
        guard enrollment.acquire() else { return nil }
        defer { Self.enrollment.release() }
        return try readStoredKeys(in: keychain)
    }

    private static func readStoredKeys(in keychain: any KeychainStoring) throws(BackupKeyError) -> BackupKeys? {
        let id: Data?
        let auth: Data?
        let archive: Data?
        do {
            guard try keychain.get(.backupEnrollmentPending) == nil else { return nil }
            id = try keychain.get(.backupId)
            auth = try keychain.get(.backupAuthKey)
            archive = try keychain.get(.backupArchiveKey)
        } catch {
            throw .cryptoUnavailable
        }
        guard let id, let auth, let archive else { return nil }
        return try BackupKeys(authKeyBytes: auth, archiveKey: archive, backupId: id)
    }
}
