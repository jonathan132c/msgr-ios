import Foundation

/// What a new device's linking QR code carries (MSGR-7.3-IOS; the device-linking contract shared with
/// MSGR-7.2-ANDROID and opened by the desktop / tablet client, MSGR-10.1-XREPO — docs/provisioning.md):
/// `msgr://link?address=<provisioning address>&key=<unpadded base64url of the new device's 33-byte public key>`.
///
/// Invariants:
/// - The scheme is `msgr` and the host `link` (both case-insensitive), with no path, user, port or fragment; anything
///   else is refused.
/// - `address` and `key` each appear exactly once and are non-empty unpadded base64url (`[A-Za-z0-9_-]`); the address
///   is only ever used as one URL path segment (`PUT /provisioning/{address}`).
/// - `publicKey` is exactly 33 bytes and starts with 0x05 (libsignal's Curve25519 type byte followed by the X25519
///   key); a 32-byte key or another type byte is refused.
/// - Every refusal is the one `LinkingQRPayloadError`, whose description is the screen's copy ("That's not a msgr
///   linking code") and never echoes the scanned text.
public struct LinkingQRPayload: Equatable, Hashable, Sendable {
    /// The serialized public key's length: the type byte and 32 key bytes.
    public static let publicKeyLength = 33
    /// libsignal's type byte for a Curve25519 public key.
    public static let publicKeyType: UInt8 = 0x05
    /// The contract's scheme and host.
    public static let scheme = "msgr"
    public static let host = "link"

    /// The new device's provisioning address (where `PUT /provisioning/{address}` delivers the envelope).
    public let address: String
    /// The new device's serialized public key: 0x05 followed by 32 bytes.
    public let publicKey: Data

    /// Parses a scanned code's text. Surrounding whitespace is ignored; everything the contract refuses throws.
    public init(_ text: String) throws(LinkingQRPayloadError) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == Self.scheme,
              components.host?.lowercased() == Self.host,
              components.path.isEmpty,
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil,
              let items = components.queryItems
        else { throw LinkingQRPayloadError() }
        guard let address = Self.single("address", in: items),
              let key = Self.single("key", in: items),
              let publicKey = Self.base64URLDecoded(key),
              publicKey.count == Self.publicKeyLength,
              publicKey.first == Self.publicKeyType
        else { throw LinkingQRPayloadError() }
        self.address = address
        self.publicKey = publicKey
    }

    /// The code's text for `address` and `publicKey` (the new-device side and tests; the phone only parses).
    public static func text(address: String, publicKey: Data) -> String {
        "\(scheme)://\(host)?address=\(address)&key=\(base64URLEncoded(publicKey))"
    }

    /// Unpadded base64url of `data`.
    public static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The bytes of unpadded base64url `text`, or nil when it is empty or not strictly base64url.
    static func base64URLDecoded(_ text: String) -> Data? {
        guard isBase64URL(text), text.count % 4 != 1 else { return nil }
        var standard = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        return Data(base64Encoded: standard)
    }

    /// The value of the one query item named `name`: nil when it is absent, repeated, empty or not base64url.
    private static func single(_ name: String, in items: [URLQueryItem]) -> String? {
        let matching = items.filter { $0.name == name }
        guard matching.count == 1, let value = matching[0].value, isBase64URL(value) else { return nil }
        return value
    }

    private static func isBase64URL(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "A" ... "Z", "a" ... "z", "0" ... "9", "-", "_": true
            default: false
            }
        }
    }
}

/// A scanned code is not a msgr linking code. Payload-free: its description is the screen's copy and never repeats
/// what was scanned.
public struct LinkingQRPayloadError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The copy the scanner shows.
    public static let message = "That's not a msgr linking code"

    public init() {}

    public var description: String {
        Self.message
    }
}
