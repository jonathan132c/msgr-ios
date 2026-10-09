import Foundation

/// The registration verification code the server sent by SMS.
///
/// Invariant: `value` is exactly `length` (6) ASCII digits; surrounding whitespace is trimmed, anything else is
/// refused. It is a one-time secret, so `description` is redacted and the value only leaves through `value`.
public struct VerificationCode: Equatable, Hashable, Sendable {
    public static let length = 6

    public let value: String

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == Self.length, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        value = trimmed
    }
}

extension VerificationCode: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "VerificationCode(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
