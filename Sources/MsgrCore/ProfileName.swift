import Foundation

/// The name a person chose for their private profile (MSGR-2.9-IOS): what a peer who holds their profile key sees on
/// the chat row, the conversation header, the avatar initials and a local notification's title.
///
/// Invariants: `value` is trimmed of surrounding whitespace and newlines, never blank, and at most `maxLength` (64)
/// characters (longer input is cut, like `DeviceName`). It is a person's name, so `description` is redacted: an
/// accidental interpolation never puts it in a log line. It only ever leaves the device as `ProfileCipher` ciphertext.
public struct ProfileName: Equatable, Hashable, Sendable {
    /// The longest name kept, in characters. The live editor also checks the cipher's UTF-8 byte limit before
    /// saving: Unicode characters can use more than two bytes, and over-budget text is refused without truncation.
    public static let maxLength = 64

    public let value: String

    /// Returns nil when the trimmed input is empty.
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        value = String(trimmed.prefix(Self.maxLength))
    }
}

extension ProfileName: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "ProfileName(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}

/// The profile's "about" line (MSGR-2.9-IOS). Unlike a name it may be empty (no about text).
///
/// Invariants: `value` is trimmed and at most `maxLength` (140) characters; `description` is redacted.
public struct ProfileAbout: Equatable, Hashable, Sendable {
    /// The longest about text kept, in characters.
    public static let maxLength = 140

    /// No about text.
    public static let empty = ProfileAbout(trimmed: "")

    public let value: String

    /// Never nil for valid text; kept failable like every validated value type so a later rule can refuse input.
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(trimmed: String(trimmed.prefix(Self.maxLength)))
    }

    private init(trimmed: String) {
        value = trimmed
    }
}

extension ProfileAbout: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "ProfileAbout(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
