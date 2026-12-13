import Foundation
import LibSignalClient
import Security

/// Why a profile field could not be sealed or opened. Payload-free: no case carries a key, a plaintext or a ciphertext.
public enum ProfileCipherError: Error, Equatable, Sendable {
    /// The profile key is not exactly 32 bytes.
    case invalidKey
    /// The plaintext does not fit its field (its UTF-8 is longer than the padding bucket, it holds a NUL byte, or the
    /// avatar's ciphertext would pass `maxAvatarCiphertext`). Nothing was sealed.
    case plaintextTooLong
    /// The ciphertext is not base64, has an unknown version, is truncated, or does not authenticate under this key
    /// (a wrong key, a tampered byte, another field's ciphertext).
    case decryptFailed
    /// LibSignalClient could not derive the key or run the cipher.
    case cipherUnavailable
}

/// Encrypts and decrypts this account's private profile (MSGR-2.9-IOS; `docs/profile-cipher.md` is the cross-client
/// contract and its vectors are pinned by `ProfileCipherVectorTests`).
///
/// Invariants:
/// - All profile cryptography comes from LibSignalClient (`hkdf`, `Aes256GcmEncryption` / `Aes256GcmEncryptedData`)
///   — never CryptoKit or a hand-rolled primitive.
/// - Each field has its own key: HKDF-SHA256 over the 32-byte profile key, empty salt, info
///   `msgr-profile-v1/name`, `msgr-profile-v1/about`, `msgr-profile-v1/avatar` or `msgr-profile-v1/flags`, 32 bytes
///   out. A ciphertext of one field therefore never opens as another.
/// - Each seal uses a fresh random 12-byte nonce (an injected one only for the documented vectors). The sealed form is
///   `0x01 (version) || nonce || ciphertext || 16-byte tag`; name and about travel as standard base64 of it, the avatar
///   as those raw bytes (the object store holds binary).
/// - Name and about are UTF-8, zero-padded to a fixed bucket (`nameBucket` 128 B, `aboutBucket` 512 B) so their length
///   is hidden; opening strips trailing zeros. Text holding a NUL byte or longer than its bucket is refused, never cut.
/// - The avatar is one seal of the JPEG; its sealed form is at most `maxAvatarCiphertext` (1 MiB, the server's cap).
/// - The flags (MSGR-33.7-IOS) are one of two canonical JSON literals zero-padded to `flagsBucket` (32 B); `openFlags`
///   answers `true` / `false` only for those exact bytes and `nil` ("no flag") for anything else.
/// - Nothing here logs.
public enum ProfileCipher {
    /// The sealed form's version byte.
    public static let version: UInt8 = 0x01
    /// The padded size of a name, in bytes.
    public static let nameBucket = 128
    /// The padded size of an about text, in bytes.
    public static let aboutBucket = 512
    /// The padded size of the flags plaintext, in bytes (a sealed flags value is always 61 bytes).
    public static let flagsBucket = 32
    /// The largest sealed avatar the server stores (`AVATAR_MAX_BYTES` on msgr-server).
    public static let maxAvatarCiphertext = 1_048_576
    /// Version byte + nonce + tag.
    public static let overhead = 1 + Aes256GcmEncryptedData.nonceLength + Aes256GcmEncryptedData.authenticationTagLength

    /// Which profile field a key is derived for.
    public enum Field: String, Sendable, CaseIterable {
        case name
        case about
        case avatar
        case flags

        /// The HKDF info string.
        public var info: String {
            "msgr-profile-v1/\(rawValue)"
        }
    }

    /// Produces a nonce for one seal; the default is 12 random bytes.
    public typealias NonceSource = @Sendable () throws -> Data

    /// 12 bytes from the system random source (`SecRandomCopyBytes`, as the database key is made).
    public static let randomNonce: NonceSource = {
        var nonce = Data(count: Aes256GcmEncryptedData.nonceLength)
        let status = nonce.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, Aes256GcmEncryptedData.nonceLength, base)
        }
        guard status == errSecSuccess else { throw ProfileCipherError.cipherUnavailable }
        return nonce
    }

    // MARK: - Text fields

    /// Seals `text` as `field` (name or about only; any other field is refused) under `profileKey`: base64 of the
    /// sealed padded UTF-8.
    public static func sealText(
        _ text: String,
        field: Field,
        profileKey: Data,
        nonce: NonceSource = randomNonce
    ) throws(ProfileCipherError) -> String {
        guard let bucket = bucket(for: field) else { throw .plaintextTooLong }
        var bytes = Data(text.utf8)
        guard bytes.count <= bucket, !bytes.contains(0) else { throw .plaintextTooLong }
        bytes.append(Data(count: bucket - bytes.count))
        return try seal(bytes, field: field, profileKey: profileKey, nonce: nonce).base64EncodedString()
    }

    /// Opens a base64 `sealed` name or about text; the text without its padding.
    public static func openText(_ sealed: String, field: Field, profileKey: Data) throws(ProfileCipherError) -> String {
        guard let data = Data(base64Encoded: sealed) else { throw .decryptFailed }
        var plaintext = try open(data, field: field, profileKey: profileKey)
        while plaintext.last == 0 {
            plaintext.removeLast()
        }
        guard let text = String(data: plaintext, encoding: .utf8) else { throw .decryptFailed }
        return text
    }

    /// The padding bucket of a free-text field; nil for the avatar (sealed unpadded) and the flags (sealed only through
    /// `sealFlags`, which can only produce the two canonical literals), so `sealText` refuses both.
    private static func bucket(for field: Field) -> Int? {
        switch field {
        case .name: nameBucket
        case .about: aboutBucket
        case .avatar, .flags: nil
        }
    }

    // MARK: - Avatar

    /// Seals an avatar JPEG; the raw sealed bytes the object store receives.
    public static func sealAvatar(
        _ jpeg: Data,
        profileKey: Data,
        nonce: NonceSource = randomNonce
    ) throws(ProfileCipherError) -> Data {
        guard jpeg.count + overhead <= maxAvatarCiphertext else { throw .plaintextTooLong }
        return try seal(jpeg, field: .avatar, profileKey: profileKey, nonce: nonce)
    }

    /// Opens a sealed avatar downloaded from the object store.
    public static func openAvatar(_ sealed: Data, profileKey: Data) throws(ProfileCipherError) -> Data {
        guard sealed.count <= maxAvatarCiphertext else { throw .decryptFailed }
        return try open(sealed, field: .avatar, profileKey: profileKey)
    }

    // MARK: - Flags

    /// The two canonical plaintexts of the flags field (`docs/profile-cipher.md`): one JSON key, no whitespace.
    private static let flagsTrue = Data(#"{"screenshotsAllowed":true}"#.utf8)
    private static let flagsFalse = Data(#"{"screenshotsAllowed":false}"#.utf8)

    /// Seals whether this account's primary device allows screenshots (MSGR-33.7-IOS): one of the two canonical
    /// literals, zero-padded to `flagsBucket` bytes, base64 of the sealed form (`flagsCiphertext`).
    public static func sealFlags(
        screenshotsAllowed: Bool,
        profileKey: Data,
        nonce: NonceSource = randomNonce
    ) throws(ProfileCipherError) -> String {
        var bytes = screenshotsAllowed ? flagsTrue : flagsFalse
        bytes.append(Data(count: flagsBucket - bytes.count))
        return try seal(bytes, field: .flags, profileKey: profileKey, nonce: nonce).base64EncodedString()
    }

    /// Opens a base64 `flagsCiphertext`: `true` / `false` only for a value that is base64, version 1, authenticates
    /// under the flags key, is exactly `flagsBucket` bytes and, with its trailing zeros stripped, is byte-equal to
    /// one of the two canonical literals. Everything else — tampered, truncated, another field's ciphertext, a wrong
    /// key, an
    /// authentic but non-canonical plaintext — is `nil` ("no flag"), never a guessed `false`, so a caller that shows a
    /// warning only for `true` can never be pushed into showing one.
    public static func openFlags(_ sealed: String, profileKey: Data) -> Bool? {
        guard let data = Data(base64Encoded: sealed),
              var plaintext = try? open(data, field: .flags, profileKey: profileKey),
              plaintext.count == flagsBucket
        else { return nil }
        while plaintext.last == 0 {
            plaintext.removeLast()
        }
        switch plaintext {
        case flagsTrue: return true
        case flagsFalse: return false
        default: return nil
        }
    }

    // MARK: - Primitives

    /// The 32-byte AES key for `field`.
    public static func fieldKey(_ field: Field, profileKey: Data) throws(ProfileCipherError) -> Data {
        guard profileKey.count == 32 else { throw .invalidKey }
        do {
            return try hkdf(outputLength: 32, inputKeyMaterial: profileKey, salt: Data(), info: Data(field.info.utf8))
        } catch {
            throw .cipherUnavailable
        }
    }

    private static func seal(
        _ plaintext: Data,
        field: Field,
        profileKey: Data,
        nonce makeNonce: NonceSource
    ) throws(ProfileCipherError) -> Data {
        let key = try fieldKey(field, profileKey: profileKey)
        let nonce: Data
        do {
            nonce = try makeNonce()
        } catch {
            throw .cipherUnavailable
        }
        guard nonce.count == Aes256GcmEncryptedData.nonceLength else { throw .cipherUnavailable }
        do {
            let cipher = try Aes256GcmEncryption(key: key, nonce: nonce, associatedData: Data())
            var ciphertext = plaintext
            try cipher.encrypt(&ciphertext)
            let tag = try cipher.computeTag()
            let sealed = Aes256GcmEncryptedData(nonce: nonce, ciphertext: ciphertext, authenticationTag: tag)
            return Data([version]) + sealed.concatenate()
        } catch {
            throw .cipherUnavailable
        }
    }

    private static func open(_ sealed: Data, field: Field, profileKey: Data) throws(ProfileCipherError) -> Data {
        let key = try fieldKey(field, profileKey: profileKey)
        guard sealed.count >= overhead, sealed.first == version else { throw .decryptFailed }
        do {
            let parts = try Aes256GcmEncryptedData(concatenated: Data(sealed.dropFirst()))
            return try parts.decrypt(key: key)
        } catch {
            throw .decryptFailed
        }
    }
}
