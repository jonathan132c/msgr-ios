import Foundation
import LibSignalClient
import MsgrCore

/// Why backup keys could not be derived or used. Payload-free: no case carries a key or a recovery string.
public enum BackupKeyError: Error, Equatable, Sendable {
    /// Stored or supplied key bytes are not the expected length or not a usable libsignal key.
    case invalidKey
    /// LibSignalClient could not derive, sign or hash.
    case cryptoUnavailable
}

/// The keys a recovery key derives (MSGR-9.3-IOS; the secure-backup contract shared with MSGR-9.1-SERVER and
/// MSGR-9.2-ANDROID, docs/secure-backups.md, pinned by `BackupKeysVectorTests`).
///
/// Invariants:
/// - Every key is HKDF-SHA256 (LibSignalClient `hkdf`, empty salt) over the recovery key's 40 bytes: `backupId`
///   (16 bytes, info `msgr-backup-id`), the auth private key (32 bytes, info `msgr-backup-auth`, a LibSignalClient
///   `PrivateKey` whose public key serializes as `0x05 || X25519`) and `archiveKey` (32 bytes, info
///   `msgr-backup-archive`); an attachment's media key is HKDF-SHA256 over `archiveKey` with info
///   `msgr-backup-media:<attachmentId>`.
/// - The recovery key itself is not kept here (only what it derives), and nothing here logs. The derived auth key's
///   32 raw bytes, `archiveKey` and `backupId` are what the Keychain holds (`KeychainItem.backupAuthKey`,
///   `.backupArchiveKey`, `.backupId`), so `init(authKeyBytes:archiveKey:backupId:)` rebuilds the same keys without
///   the recovery key.
public struct BackupKeys: Sendable {
    /// HKDF info strings of the contract.
    public static let backupIdInfo = "msgr-backup-id"
    public static let authInfo = "msgr-backup-auth"
    public static let archiveInfo = "msgr-backup-archive"
    public static let mediaInfoPrefix = "msgr-backup-media:"
    /// Lengths of the contract.
    public static let backupIdLength = 16
    public static let keyLength = 32

    /// The 16-byte id the server files the backup under (`X-Backup-Id`, base64).
    public let backupId: Data
    /// The 32 HKDF bytes the auth key is made of: what the Keychain stores as `backupAuthKey`.
    public let authKeyBytes: Data
    /// The 33-byte serialized auth public key (`0x05 || X25519`) that `PUT /backups/auth` registers.
    public let authPublicKey: Data
    /// The 32-byte archive key (`backupArchiveKey`).
    public let archiveKey: Data

    /// Derives every key from `recoveryKey`.
    public init(recoveryKey: RecoveryKey) throws(BackupKeyError) {
        let material = recoveryKey.value
        let backupId = try Self.derive(material, info: Self.backupIdInfo, length: Self.backupIdLength)
        let auth = try Self.derive(material, info: Self.authInfo, length: Self.keyLength)
        let archive = try Self.derive(material, info: Self.archiveInfo, length: Self.keyLength)
        try self.init(authKeyBytes: auth, archiveKey: archive, backupId: backupId)
    }

    /// Rebuilds the keys from what the Keychain holds (MSGR-9.4-IOS's daily backup runs without the recovery key).
    public init(authKeyBytes: Data, archiveKey: Data, backupId: Data) throws(BackupKeyError) {
        guard authKeyBytes.count == Self.keyLength,
              archiveKey.count == Self.keyLength,
              backupId.count == Self.backupIdLength
        else { throw .invalidKey }
        self.backupId = backupId
        self.authKeyBytes = authKeyBytes
        self.archiveKey = archiveKey
        authPublicKey = try Self.privateKey(authKeyBytes).publicKey.serialize()
    }

    /// The libsignal auth private key (the XEdDSA signer), rebuilt from its 32 bytes for each use.
    public func authPrivateKey() throws(BackupKeyError) -> PrivateKey {
        try Self.privateKey(authKeyBytes)
    }

    private static func privateKey(_ bytes: Data) throws(BackupKeyError) -> PrivateKey {
        do {
            return try PrivateKey(bytes)
        } catch {
            throw .invalidKey
        }
    }

    /// The media key of one attachment: HKDF-SHA256 over `archiveKey`, info `msgr-backup-media:<attachmentId>`.
    public func mediaKey(attachmentId: String) throws(BackupKeyError) -> Data {
        try Self.derive(archiveKey, info: Self.mediaInfoPrefix + attachmentId, length: Self.keyLength)
    }

    private static func derive(_ material: Data, info: String, length: Int) throws(BackupKeyError) -> Data {
        do {
            return try hkdf(outputLength: length, inputKeyMaterial: material, salt: Data(), info: Data(info.utf8))
        } catch {
            throw .cryptoUnavailable
        }
    }
}
