/// The Keychain accounts msgr stores, and the byte format of each. The raw value is the `kSecAttrAccount`.
///
/// Invariant: these are the only items; each is written with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and
/// never synchronized (see `MsgrKeychain`). The registration-lock PIN is deliberately NOT an item: it lives in memory
/// for one `POST /registration` call and is never persisted anywhere.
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
}
