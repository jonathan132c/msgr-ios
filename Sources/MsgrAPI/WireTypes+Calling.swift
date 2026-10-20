import Foundation

/// `GET /calling/turn` response (MSGR-8.1-SERVER, consumed by MSGR-8.3-IOS): short-lived TURN credentials for the
/// coturn relay — coturn's use-auth-secret scheme, `username` = `<expiry-epoch>:<aci>`, `password` = its HMAC — and
/// every relay URI (plain and TLS transport). `ttl` is the credential lifetime in seconds.
///
/// Invariants: the password is a secret for the lifetime of `ttl`; `description` / `debugDescription` redact both
/// credential fields, so interpolating the value can never leak them. Nothing in MsgrAPI logs it.
public struct TurnCredentials: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let username: String
    public let password: String
    public let uris: [String]
    public let ttl: Int

    public init(username: String, password: String, uris: [String], ttl: Int) {
        self.username = username
        self.password = password
        self.uris = uris
        self.ttl = ttl
    }

    public var description: String {
        "TurnCredentials(uris: \(uris.count), ttl: \(ttl), <redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
