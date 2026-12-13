import Foundation

// MSGR-2.9-IOS: the wire bodies of MSGR-2.2-SERVER's profile routes and MSGR-2.3-SERVER's discovery routes. Ciphertext
// fields are the base64 strings `ProfileCipher` produced, carried verbatim; the server never sees a profile key, a
// plaintext name or a phone number.

// MARK: - Profiles

/// `PUT /profile` request: the sealed name and about text (standard base64, each 1–4096 decoded bytes on the server)
/// and, when the profile has an avatar, the object key `POST /profile/avatar/upload-url` issued for it.
///
/// `flagsCiphertext` (MSGR-33.7-IOS, `docs/profile-cipher.md` "Flags") is the sealed screenshot flag, written by the
/// PRIMARY device only. It is a required initializer argument with no default so every caller states whether it owns
/// the flag, and `nil` is OMITTED from the body (the synthesized encoder never writes `null`): the relay keeps its
/// stored value when the key is absent, which is exactly what a linked device's write must do.
public struct ProfileWriteRequest: Codable, Equatable, Sendable {
    public let nameCiphertext: String
    public let aboutCiphertext: String
    public let avatarKey: String?
    public let flagsCiphertext: String?

    public init(nameCiphertext: String, aboutCiphertext: String, avatarKey: String?, flagsCiphertext: String?) {
        self.nameCiphertext = nameCiphertext
        self.aboutCiphertext = aboutCiphertext
        self.avatarKey = avatarKey
        self.flagsCiphertext = flagsCiphertext
    }
}

/// `GET /profile/{aci}` response: everything is ciphertext except the account's public identity key; `avatarUrl` is a
/// short-lived presigned object-store URL, present only when the profile has an avatar.
///
/// `updatedAt` (MSGR-1.13-SERVER, required, never null) is the server's OPAQUE version token of the stored profile: it
/// changes on every `PUT /profile`. It is compared for equality only — never parsed or ordered as a time — so a client
/// can tell "the same profile as last time" (keep the cached avatar) from "a new one" (download it again).
///
/// `flagsCiphertext` (MSGR-33.7-IOS, MSGR-33.2-SERVER) is the account's sealed screenshot flag; absent or `null` (a
/// relay that has none yet, or an account that never published one) decodes to nil, which a reader treats as "no
/// flag" — never a decode failure, so an older relay cannot break a profile fetch.
public struct ProfileResponse: Codable, Equatable, Sendable {
    public let nameCiphertext: String
    public let aboutCiphertext: String
    public let identityKey: String
    public let updatedAt: String
    public let avatarUrl: String?
    public let flagsCiphertext: String?

    public init(
        nameCiphertext: String,
        aboutCiphertext: String,
        identityKey: String,
        updatedAt: String,
        avatarUrl: String?,
        flagsCiphertext: String? = nil
    ) {
        self.nameCiphertext = nameCiphertext
        self.aboutCiphertext = aboutCiphertext
        self.identityKey = identityKey
        self.updatedAt = updatedAt
        self.avatarUrl = avatarUrl
        self.flagsCiphertext = flagsCiphertext
    }
}

/// `POST /profile/avatar/upload-url` request: the encrypted avatar's exact size (1 … 1,048,576 bytes), which the
/// presigned PUT is signed for.
public struct AvatarUploadURLRequest: Codable, Equatable, Sendable {
    public let contentLength: Int

    public init(contentLength: Int) {
        self.contentLength = contentLength
    }
}

/// `POST /profile/avatar/upload-url` response: the server-minted object key to claim in `PUT /profile`, the presigned
/// absolute URL to `PUT` the sealed avatar to, and the headers that PUT must carry unchanged (`content-length`).
public struct AvatarUploadURLResponse: Codable, Equatable, Sendable {
    public let avatarKey: String
    public let uploadUrl: String
    public let uploadHeaders: [String: String]

    public init(avatarKey: String, uploadUrl: String, uploadHeaders: [String: String]) {
        self.avatarKey = avatarKey
        self.uploadUrl = uploadUrl
        self.uploadHeaders = uploadHeaders
    }
}

// MARK: - Discovery

/// `PUT /accounts/discoverability` request: whether contact discovery may match this account by its number.
public struct DiscoverabilityRequest: Codable, Equatable, Sendable {
    public let byNumber: Bool

    public init(byNumber: Bool) {
        self.byNumber = byNumber
    }
}

/// `GET /discovery/pepper` response: base64 of the HMAC key's bytes.
public struct DiscoveryPepperResponse: Codable, Equatable, Sendable {
    public let pepper: String

    public init(pepper: String) {
        self.pepper = pepper
    }
}

/// `POST /discovery/numbers` request: 1 … 1,000 number hashes (standard base64 HMAC-SHA256), never a number.
public struct DiscoveryNumbersRequest: Codable, Equatable, Sendable {
    public let hashes: [String]

    public init(hashes: [String]) {
        self.hashes = hashes
    }
}

/// `POST /discovery/numbers` response: the hashes that matched a discoverable account, with its aci.
public struct DiscoveryNumbersResponse: Codable, Equatable, Sendable {
    public struct Match: Codable, Equatable, Sendable {
        public let numberHash: String
        public let aci: String

        public init(numberHash: String, aci: String) {
            self.numberHash = numberHash
            self.aci = aci
        }
    }

    public let matches: [Match]

    public init(matches: [Match]) {
        self.matches = matches
    }
}
