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
/// `backupArchiveKey` to the Keychain (`MsgrKeychain`: WhenUnlockedThisDeviceOnly, non-synchronizable).
///
/// Invariants:
/// - A failed derivation or registration writes nothing; a failed Keychain write deletes all three items (all or
///   none), so a half-configured device never reports backups as set up.
/// - The 40-byte recovery key and its written form are never stored or logged: they are used to derive and dropped.
/// - The request carries no device credential (a backup belongs to the recovery key, not the account).
public struct BackupEnroller: Sendable {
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
    public func enroll(_ recoveryKey: RecoveryKey) async throws(BackupEnrollmentFailure) -> BackupKeys {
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
        do {
            try keychain.set(keys.backupId, for: .backupId)
            try keychain.set(keys.authKeyBytes, for: .backupAuthKey)
            try keychain.set(keys.archiveKey, for: .backupArchiveKey)
        } catch {
            for item in Self.items {
                try? keychain.delete(item)
            }
            throw .keychainUnavailable
        }
        return keys
    }

    /// The stored backup keys, or nil when this device has none (never enrolled, or a partial write).
    public static func storedKeys(in keychain: any KeychainStoring) throws(BackupKeyError) -> BackupKeys? {
        let id: Data?
        let auth: Data?
        let archive: Data?
        do {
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
