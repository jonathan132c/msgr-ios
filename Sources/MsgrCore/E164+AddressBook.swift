import Foundation

public extension E164 {
    /// Normalises a number as an address book stores it (MSGR-2.9-IOS contact discovery), or nil when it cannot be
    /// one valid `E164`:
    /// - "+44 20 7946 0958" is international already;
    /// - "0044 20 7946 0958" uses the "00" international prefix, read as "+";
    /// - "020 7946 0958" (a national number with a trunk "0") and "(555) 010-1234" (no trunk prefix) take
    ///   `defaultCallingCode`, the device region's code, with one leading trunk "0" dropped.
    /// Separators (spaces, parentheses, "-", ".") and the invisible direction marks Contacts can insert are dropped;
    /// any other character (a letter, an extension such as ";123" or "ext.") refuses the number rather than guessing.
    /// The result passes every `E164` invariant; a number valid only in another region is not invented.
    init?(addressBook raw: String, defaultCallingCode: CallingCode) {
        var cleaned = ""
        for scalar in raw.unicodeScalars where !Self.invisibleMarks.contains(scalar) {
            cleaned.unicodeScalars.append(scalar)
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("+") {
            self.init(trimmed)
            return
        }
        var digits = ""
        for character in trimmed {
            if character.isASCII, character.isNumber {
                digits.append(character)
            } else if !Self.separators.contains(character) {
                return nil
            }
        }
        if digits.hasPrefix("00") {
            self.init("+" + digits.dropFirst(2))
            return
        }
        if digits.hasPrefix("0") {
            digits.removeFirst()
        }
        guard !digits.isEmpty else { return nil }
        self.init(defaultCallingCode.prefix + digits)
    }

    /// Unicode direction / formatting marks some address books wrap numbers in (LRM, RLM, LRE … PDF, LRI … PDI).
    internal static let invisibleMarks: Set<Unicode.Scalar> = [
        "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{00A0}",
    ]
}

public extension CallingCode {
    /// The picker row for an ISO 3166-1 alpha-2 region ("GB"), case-insensitively; nil when the picker has none.
    static func forRegion(_ region: String) -> CallingCode? {
        let upper = region.uppercased()
        return all.first { $0.region == upper }
    }
}
