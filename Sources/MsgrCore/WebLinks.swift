import Foundation

/// The web links of a message body (MSGR-5.11-IOS's detection, moved here by MSGR-5.13-IOS so the conversation screen,
/// the send path and the receive path all agree on what "a URL in the message body" is): pure string parsing, no
/// network, no logging.
///
/// Only an absolute `http://` or `https://` URL is a link. Detection starts at those prefixes (any letter case) at the
/// start of a token, so `javascript:`, `data:`, `file:`, app schemes such as `msgr://` and bare hosts
/// (`www.example.com`) are never links. A candidate runs to the next whitespace (or `<`, `>`, `"`), sheds the trailing
/// sentence punctuation and any unbalanced closing bracket, and is kept only if `URL` parses it to an http(s) URL with
/// a host (`isAllowed`). Query strings and fragments are kept as written; a match's `url` is what `URL(string:)` makes
/// of the characters it covers (an internationalized host may come back encoded).
public enum WebLinks {
    /// One link found in a body: where it sits in the text and the validated destination it opens.
    public struct Match: Equatable, Sendable {
        public let range: Range<String.Index>
        public let url: URL
    }

    /// The only schemes a link may open.
    public static let allowedSchemes: Set<String> = ["http", "https"]

    private static let prefixes = ["https://", "http://"]
    /// Sentence punctuation that ends a link's sentence rather than its destination.
    private static let trailingPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "…", "'", "\u{2019}", "\u{201D}",
    ]
    /// A closing bracket at the end belongs to the link only when the link opens it too.
    private static let closingBrackets: [Character: Character] = [")": "(", "]": "[", "}": "{"]
    /// Characters that never occur unescaped in a URL and end a candidate besides whitespace.
    private static let terminators: Set<Character> = ["<", ">", "\"", "\u{201C}"]
    /// Characters that, right before a prefix, make it the tail of another word or scheme (`xhttps://`).
    private static let wordJoiners: Set<Character> = ["+", "-", ".", "/", ":", "@", "_"]

    /// Every http(s) link in `text`, in order.
    public static func links(in text: String) -> [Match] {
        var matches: [Match] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard startsToken(at: index, in: text), let afterPrefix = prefixEnd(at: index, in: text) else {
                index = text.index(after: index)
                continue
            }
            var end = afterPrefix
            while end < text.endIndex, !text[end].isWhitespace, !terminators.contains(text[end]) {
                end = text.index(after: end)
            }
            let linkEnd = trimmedEnd(text[index ..< end])
            if let url = validated(String(text[index ..< linkEnd])) {
                matches.append(Match(range: index ..< linkEnd, url: url))
            }
            index = end
        }
        return matches
    }

    /// Whether `url` is an http(s) URL with a non-empty host (letters or digits).
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme),
              let host = url.host(percentEncoded: false)
        else { return false }
        return host.contains { $0.isLetter || $0.isNumber }
    }

    private static func startsToken(at index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return !(previous.isLetter || previous.isNumber || wordJoiners.contains(previous))
    }

    /// The index after an `http://` / `https://` prefix (any case) at `start`, or nil.
    private static func prefixEnd(at start: String.Index, in text: String) -> String.Index? {
        for prefix in prefixes {
            var cursor = start
            var matched = true
            for expected in prefix {
                guard cursor < text.endIndex, text[cursor].lowercased() == String(expected) else {
                    matched = false
                    break
                }
                cursor = text.index(after: cursor)
            }
            if matched {
                return cursor
            }
        }
        return nil
    }

    /// Where `candidate`'s destination ends once trailing punctuation and unbalanced closing brackets are shed.
    private static func trimmedEnd(_ candidate: Substring) -> String.Index {
        var candidate = candidate
        while let last = candidate.last {
            if trailingPunctuation.contains(last) {
                candidate = candidate.dropLast()
            } else if isUnbalancedClosingBracket(last, in: candidate) {
                candidate = candidate.dropLast()
            } else {
                break
            }
        }
        return candidate.endIndex
    }

    /// Whether `character` closes a bracket that `text` opens fewer times than it closes.
    private static func isUnbalancedClosingBracket(_ character: Character, in text: Substring) -> Bool {
        guard let opener = closingBrackets[character] else { return false }
        return occurrences(of: character, in: text) > occurrences(of: opener, in: text)
    }

    private static func occurrences(of character: Character, in text: Substring) -> Int {
        text.reduce(0) { $1 == character ? $0 + 1 : $0 }
    }

    private static func validated(_ candidate: String) -> URL? {
        guard let url = URL(string: candidate), isAllowed(url) else { return nil }
        return url
    }
}
