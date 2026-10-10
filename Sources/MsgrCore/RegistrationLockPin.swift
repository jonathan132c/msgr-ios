import Foundation

/// The registration-lock PIN a user types when re-registering a number that carries a registration lock (423).
///
/// Invariants: `value` is at least `minLength` (6) ASCII digits, nothing else. It lives in memory only — it is never
/// a Keychain item, never persisted, never logged — so `description` is redacted.
public struct RegistrationLockPin: Equatable, Hashable, Sendable {
    public static let minLength = 6

    public let value: String

    public init?(_ raw: String) {
        guard raw.count >= Self.minLength, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        value = raw
    }
}

extension RegistrationLockPin: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RegistrationLockPin(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
