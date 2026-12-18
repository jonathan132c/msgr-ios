import Foundation

/// The primary device's published flags (MSGR-33.7-IOS; `docs/profile-cipher.md` "Flags").
///
/// One boolean today: whether the account's primary device allows screenshots. A reader shows the warning dot ONLY for
/// a flags string that opens to `screenshotsAllowed == true`; absent, unreadable or false shows none.
public struct ProfileFlags: Equatable, Sendable {
    /// The primary device's Block screenshots setting is OFF.
    public let screenshotsAllowed: Bool

    /// - Parameter screenshotsAllowed: whether the primary device allows screenshots.
    public init(screenshotsAllowed: Bool) {
        self.screenshotsAllowed = screenshotsAllowed
    }

    /// The canonical JSON bytes both clients seal: `{"screenshotsAllowed":true}` or `{"screenshotsAllowed":false}`.
    var canonicalBytes: Data {
        Data("{\"screenshotsAllowed\":\(screenshotsAllowed ? "true" : "false")}".utf8)
    }
}

public extension ProfileCipher {
    /// The sealed flags form's length: `overhead` + the 32-byte bucket.
    static let sealedFlagsLength = overhead + flagsBucket

    /// Seals the canonical flags JSON for `screenshotsAllowed`, zero-padded to exactly `flagsBucket` bytes, as standard
    /// padded base64 (the `flagsCiphertext` the relay stores without reading it).
    static func sealFlags(
        screenshotsAllowed: Bool,
        profileKey: Data,
        nonce: NonceSource = randomNonce
    ) throws(ProfileCipherError) -> String {
        var bytes = ProfileFlags(screenshotsAllowed: screenshotsAllowed).canonicalBytes
        guard bytes.count <= flagsBucket else { throw .plaintextTooLong }
        bytes.append(Data(count: flagsBucket - bytes.count))
        return try seal(bytes, field: .flags, profileKey: profileKey, nonce: nonce).base64EncodedString()
    }

    /// Opens a base64 `flagsCiphertext`. `nil` for everything that is not a valid, authentic, canonical flags
    /// document: not base64, an unknown version, short or long input, a failed tag (tampered, wrong key or another
    /// field's ciphertext), or JSON that is not exactly the one boolean key. It never throws and never defaults to
    /// "allowed", so an unreadable string shows no dot.
    static func openFlags(_ sealed: String, profileKey: Data) -> ProfileFlags? {
        guard let data = Data(base64Encoded: sealed), data.count == sealedFlagsLength, var plaintext = try? open(
            data,
            field: .flags,
            profileKey: profileKey
        ) else { return nil }
        while plaintext.last == 0 {
            plaintext.removeLast()
        }
        for candidate in [true, false] {
            let flags = ProfileFlags(screenshotsAllowed: candidate)
            if plaintext == flags.canonicalBytes {
                return flags
            }
        }
        return nil
    }
}
