/// The part of a username a person chooses (MSGR-4.9-IOS): `rowan` in `rowan.42`.
///
/// Invariants: `value` is the trimmed, lowercased input and matches the server's nickname rule (MSGR-2.1-SERVER)
/// `[a-z_][a-z0-9_]{2,31}` — 3 to 32 ASCII lowercase letters, digits or `_`, never starting with a digit. Anything
/// else is refused (nil) locally, before any request. A username is a public handle, but the typed name is still never
/// logged, so `description` is redacted.
public struct Nickname: Equatable, Hashable, Sendable {
    public static let minLength = 3
    public static let maxLength = 32

    public let value: String

    public init?(_ raw: String) {
        let folded = raw.trimmingWhitespace().lowercased()
        guard (Self.minLength ... Self.maxLength).contains(folded.count), let first = folded.first else { return nil }
        guard Self.isLetterOrUnderscore(first), folded.allSatisfy(Self.isAllowed) else { return nil }
        value = folded
    }

    private static func isLetterOrUnderscore(_ character: Character) -> Bool {
        // `isASCII` first: Character ordering is Unicode's, so a decomposed "a" + U+0301 sorts between "a" and "z".
        character.isASCII && (character == "_" || ("a" ... "z").contains(character))
    }

    private static func isAllowed(_ character: Character) -> Bool {
        isLetterOrUnderscore(character) || isDigit(character)
    }

    static func isDigit(_ character: Character) -> Bool {
        character.isASCII && ("0" ... "9").contains(character)
    }
}

/// A full, canonical username (MSGR-4.9-IOS): a `Nickname`, a dot and the two-digit discriminator the server assigned
/// (`rowan.42`).
///
/// Invariants: `value` is `"<nickname>.<discriminator>"`, trimmed and lowercased; the discriminator is exactly two
/// ASCII digits from `01` to `99` (msgr-server's `canonicalUsername`), split off at the LAST dot. This canonical
/// string is what a lookup hashes (SHA-256 over its UTF-8 bytes), so two spellings of one name always resolve alike.
/// `description` is redacted so the name never reaches a log through string interpolation.
public struct Username: Equatable, Hashable, Sendable {
    public let value: String
    public let nickname: Nickname
    /// The two digits after the dot, e.g. `"42"`.
    public let discriminator: String

    public init?(_ raw: String) {
        let folded = raw.trimmingWhitespace().lowercased()
        guard let dot = folded.lastIndex(of: ".") else { return nil }
        let digits = String(folded[folded.index(after: dot)...])
        guard let nickname = Nickname(String(folded[..<dot])),
              nickname.value == String(folded[..<dot]),
              digits.count == 2,
              digits.allSatisfy(Nickname.isDigit),
              digits != "00"
        else { return nil }
        self.nickname = nickname
        discriminator = digits
        value = "\(nickname.value).\(digits)"
    }

    /// What the Username field draws read-only after the nickname: `".42"`.
    public var suffix: String {
        ".\(discriminator)"
    }
}

extension Nickname: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "Nickname(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}

extension Username: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "Username(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}

private extension String {
    /// Leading and trailing spaces, tabs and newlines removed, without Foundation (MsgrCore has no dependencies).
    func trimmingWhitespace() -> String {
        let isSpace: (Character) -> Bool = { $0.isWhitespace || $0.isNewline }
        guard let start = firstIndex(where: { !isSpace($0) }), let end = lastIndex(where: { !isSpace($0) }) else {
            return ""
        }
        return String(self[start ... end])
    }
}
