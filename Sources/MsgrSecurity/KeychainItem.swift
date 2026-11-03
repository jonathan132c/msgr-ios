/// The Keychain accounts msgr stores, and the byte format of each. The raw value is the `kSecAttrAccount`.
///
/// Invariant: these are the only items; each is written with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
/// (MSGR-4.21-IOS, migrated from WhenUnlockedThisDeviceOnly by `KeychainAccessibilityMigration`) and never
/// synchronized (see `MsgrKeychain`). The registration-lock PIN is deliberately NOT an item: it lives in memory
/// for one `POST /registration` call and is never persisted anywhere. Neither is the secure-backup recovery key
/// (MSGR-9.3-IOS): only the three values it derives are items (so daily backups run without it); the recovery key
/// itself exists only in memory on the setup screen.
public enum KeychainItem: String, CaseIterable, Sendable {
    /// UTF-8 JSON `{"aci": String, "deviceId": Int, "password": String}`: the device's HTTP Basic credential.
    /// Written LAST at registration, so its presence marks a complete registration.
    case deviceCredential
    /// LibSignalClient `IdentityKeyPair.serialize()` bytes.
    case identityKeyPair
    /// The registration id (1...16380) as decimal UTF-8, e.g. "4711".
    case registrationId
    /// 32 raw bytes from `SecRandomCopyBytes`: the SQLCipher key for `msgr.sqlite`. MsgrStorage's `MsgrDatabase`
    /// creates it once, only when neither the key nor the database file exists, and never re-creates it while the file
    /// exists. Not a registration item: `CredentialStore.clear()` leaves it alone.
    case dbKey
    /// MSGR-9.3-IOS secure backups, docs/secure-backups.md: the 16 raw HKDF bytes (info `msgr-backup-id`) the server
    /// files the backup under (`X-Backup-Id`). Written by `BackupEnroller` only after `PUT /backups/auth` answered 2xx,
    /// together with the two keys below. Not a registration item: `CredentialStore.clear()` leaves it alone (a backup
    /// belongs to the recovery key, not the account).
    case backupId
    /// MSGR-9.3-IOS: the 32 raw HKDF bytes (info `msgr-backup-auth`) of the backup auth key, a LibSignalClient
    /// `PrivateKey` that signs every backup request. Written with `backupId`; `CredentialStore.clear()` leaves it
    /// alone.
    case backupAuthKey
    /// MSGR-9.3-IOS: the 32 raw HKDF bytes (info `msgr-backup-archive`) the archive is sealed under. Written with
    /// `backupId`; `CredentialStore.clear()` leaves it alone.
    case backupArchiveKey
    /// Version byte for an unfinished setup transaction. Present before derived-key writes and removed
    /// only after keys and preferences commit. It contains no key material; a retry may clean only these
    /// marked, uncommitted items. A committed backup never carries this marker.
    case backupEnrollmentPending
}
