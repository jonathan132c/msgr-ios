import Foundation

/// MSGR-5.20-IOS: when the composer's automatic preview may fetch a draft's link unasked. Kept apart from
/// `LinkPreviewRules` for the type length limit; pure string comparison, no network, no logging.
public extension LinkPreviewRules {
    /// The first https link of `draft` once it is complete enough to fetch unasked, or nil. It is complete when the
    /// edit from `previous` inserted it whole (a paste), or when the edit left it unchanged and its token has ended
    /// (whitespace, or a character no URL holds, follows it). An edit that changes the link's own characters means
    /// it is still being typed — and trailing punctuation alone (`https://news.` on the way to `news.example`) does
    /// not end it — so a half-typed host (`https://news.ex`) is never contacted.
    static func settledFirstHTTPSURL(in draft: String, previous: String) -> URL? {
        guard let match = firstHTTPSMatch(in: draft) else { return nil }
        let inserted = insertedRange(from: previous, to: draft)
        if inserted.lowerBound <= match.range.lowerBound, match.range.upperBound <= inserted.upperBound {
            return match.url
        }
        let unchanged = firstHTTPSMatch(in: previous).map { previous[$0.range] == draft[match.range] } ?? false
        let ended = draft[match.range.upperBound...].contains { $0.isWhitespace || linkEnders.contains($0) }
        return unchanged && ended ? match.url : nil
    }
}

/// Characters that end a link's token besides whitespace (`WebLinks`' terminators).
private let linkEnders: Set<Character> = ["<", ">", "\"", "\u{201C}"]

private func firstHTTPSMatch(in text: String) -> WebLinks.Match? {
    WebLinks.links(in: text).first { $0.url.scheme?.lowercased() == "https" }
}

/// The characters of `draft` the edit from `previous` put in: what is left between the longest common prefix and
/// the longest common suffix (empty for a pure deletion).
private func insertedRange(from previous: String, to draft: String) -> Range<String.Index> {
    var start = draft.startIndex
    var oldStart = previous.startIndex
    while start < draft.endIndex, oldStart < previous.endIndex, draft[start] == previous[oldStart] {
        start = draft.index(after: start)
        oldStart = previous.index(after: oldStart)
    }
    var end = draft.endIndex
    var oldEnd = previous.endIndex
    while end > start, oldEnd > oldStart {
        let last = draft.index(before: end)
        let oldLast = previous.index(before: oldEnd)
        guard draft[last] == previous[oldLast] else { break }
        end = last
        oldEnd = oldLast
    }
    return start ..< end
}
