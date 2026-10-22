import Foundation
import Security

/// The secure-backup recovery key (MSGR-9.3-IOS; the contract shared with MSGR-9.1-SERVER and MSGR-9.2-ANDROID,
/// docs/secure-backups.md): 40 random bytes, written as 64 characters of `alphabet`, 5 bits per character
/// most-significant bit first, displayed in 16 groups of 4.
///
/// Invariants:
/// - `value` is exactly `byteCount` (40) bytes; it is the key material every backup key is derived from.
/// - Parsing is case-insensitive and ignores whitespace, so the grouped display typed in uppercase with stray spaces
///   reads back as the same key; anything else (a character outside the alphabet such as `l`, `o`, `0` or `1`, or not
///   exactly 64 characters) is refused (nil).
/// - The key is made on this device (`generate()`, `SecRandomCopyBytes`), shown once and never persisted: it is not a
///   Keychain item, never a database column, never logged — `description` is redacted.
public struct RecoveryKey: Equatable, Hashable, Sendable {
    /// The key material's length in bytes.
    public static let byteCount = 40
    /// The written form's length: 40 bytes × 8 bits / 5 bits per character.
    public static let characterCount = 64
    /// Characters per displayed group.
    public static let groupLength = 4
    /// Displayed groups: 64 / 4.
    public static let groupCount = 16
    /// The 32 characters, in value order (0 = `a` … 31 = `9`); no `l`, `o`, `0` or `1`, which read alike.
    public static let alphabet: [Character] = Array("abcdefghijkmnpqrstuvwxyz23456789")

    /// The 40 bytes.
    public let value: Data

    /// A key from its 40 bytes; nil for any other length.
    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        value = Data(bytes)
    }

    /// Parses the written form: case-insensitive, whitespace ignored. Nil when it is not exactly 64 alphabet
    /// characters.
    public init?(_ raw: String) {
        let characters = raw.lowercased().filter { !$0.isWhitespace }
        guard characters.count == Self.characterCount else { return nil }
        var bytes = Data(capacity: Self.byteCount)
        var buffer: UInt32 = 0
        var bits = 0
        for character in characters {
            guard let index = Self.index[character] else { return nil }
            buffer = (buffer << 5) | UInt32(index)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
            }
        }
        guard bytes.count == Self.byteCount else { return nil }
        value = bytes
    }

    /// The 64-character written form (lowercase), MSB first.
    public var encoded: String {
        var output = ""
        output.reserveCapacity(Self.characterCount)
        var buffer: UInt32 = 0
        var bits = 0
        for byte in value {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(Self.alphabet[Int((buffer >> UInt32(bits)) & 0x1F)])
            }
        }
        return output
    }

    /// The 16 groups of 4 characters, in order.
    public var groups: [String] {
        let characters = Array(encoded)
        return stride(from: 0, to: characters.count, by: Self.groupLength).map {
            String(characters[$0 ..< $0 + Self.groupLength])
        }
    }

    /// The grouped display form, groups separated by one space: `aaas ea2e …`.
    public var grouped: String {
        groups.joined(separator: " ")
    }

    /// Whether `typed` is group `index` of this key, compared case-insensitively with whitespace ignored. False for an
    /// index outside 0..<16.
    public func matches(group index: Int, typed: String) -> Bool {
        guard groups.indices.contains(index) else { return false }
        return Self.normalizedGroup(typed) == groups[index]
    }

    /// `typed` as a group compares: lowercased, whitespace removed.
    public static func normalizedGroup(_ typed: String) -> String {
        String(typed.lowercased().filter { !$0.isWhitespace })
    }

    /// Why a key could not be made.
    public enum GenerationError: Error, Equatable, Sendable {
        /// The system random source failed.
        case randomUnavailable
    }

    /// Produces `count` random bytes; the default is `SecRandomCopyBytes`.
    public typealias RandomSource = @Sendable (Int) throws -> Data

    /// `count` bytes from the system random source, as the database key is made.
    public static let secureRandom: RandomSource = { count in
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else { throw GenerationError.randomUnavailable }
        return bytes
    }

    /// A fresh key made on this device.
    public static func generate(random: RandomSource = secureRandom) throws(GenerationError) -> RecoveryKey {
        let bytes: Data
        do {
            bytes = try random(byteCount)
        } catch {
            throw .randomUnavailable
        }
        guard let key = RecoveryKey(bytes: bytes) else { throw .randomUnavailable }
        return key
    }

    private static let index: [Character: Int] = Dictionary(
        uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) }
    )
}

extension RecoveryKey: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RecoveryKey(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
