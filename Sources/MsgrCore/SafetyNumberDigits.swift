/// The 60-digit safety number two people compare to know no one sits between them (MSGR-2.7-IOS): the displayable
/// half of LibSignalClient's numeric fingerprint, computed in MsgrStorage.
///
/// Invariant: `value` is exactly `length` (60) ASCII digits; whitespace anywhere (the grouped form someone reads out
/// or pastes) is stripped, anything else is refused. `groups` is always `groupCount` (12) strings of `groupLength`
/// (5) digits, the order both devices show them in. Not a secret: it is derived from public identity keys.
public struct SafetyNumberDigits: Equatable, Hashable, Sendable {
    public static let length = 60
    public static let groupLength = 5
    public static let groupCount = length / groupLength

    public let value: String

    public init?(_ raw: String) {
        let stripped = String(raw.unicodeScalars.filter { !$0.properties.isWhitespace })
        guard stripped.count == Self.length, stripped.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        value = stripped
    }

    /// The 12 groups of 5 digits, in reading order.
    public var groups: [String] {
        let characters = Array(value)
        return stride(from: 0, to: characters.count, by: Self.groupLength).map { start in
            String(characters[start ..< start + Self.groupLength])
        }
    }
}
