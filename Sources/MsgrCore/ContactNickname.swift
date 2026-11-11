/// A private nickname this account gives a contact (MSGR-18.5-IOS): the name only this account sees, on all of its
/// linked devices, in place of the contact's profile name and username. Not the username `Nickname` (the public handle
/// part of `name.NN`): this one is free text and never leaves the account.
///
/// Invariants: `value` is the input with leading and trailing whitespace (spaces, tabs, newlines) removed and holds 1
/// to `maxLength` (32) user-perceived characters — Swift `Character`s, i.e. extended grapheme clusters, never UTF-16
/// units or bytes, so a flag or a family emoji counts once. A blank or longer input is refused (nil). The nickname is
/// private, so `description` is redacted and the value never reaches a log through interpolation.
public struct ContactNickname: Equatable, Hashable, Sendable {
    /// The longest nickname, in user-perceived characters.
    public static let maxLength = 32

    public let value: String

    public init?(_ raw: String) {
        let trimmed = Self.trimmed(raw)
        guard (1 ... Self.maxLength).contains(trimmed.count) else { return nil }
        value = trimmed
    }

    /// `raw` without its leading and trailing whitespace (spaces, tabs, newlines).
    public static func trimmed(_ raw: String) -> String {
        let isSpace: (Character) -> Bool = { $0.isWhitespace || $0.isNewline }
        guard let start = raw.firstIndex(where: { !isSpace($0) }),
              let end = raw.lastIndex(where: { !isSpace($0) })
        else { return "" }
        return String(raw[start ... end])
    }

    /// `raw` cut to its first `maxLength` user-perceived characters: what an input field keeps when more is typed or
    /// pasted (the field refuses input past the cap).
    public static func capped(_ raw: String) -> String {
        raw.count > maxLength ? String(raw.prefix(maxLength)) : raw
    }
}

extension ContactNickname: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "ContactNickname(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
