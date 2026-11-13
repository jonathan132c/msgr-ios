import Foundation
import MsgrCore
import SwiftUI

/// Clickable web links in a message body (MSGR-5.11-IOS): pure string parsing, no network, no logging.
///
/// Detection is MsgrCore's `WebLinks` (moved there by MSGR-5.13-IOS, so the link-preview rules of the send and receive
/// paths use the very same notion of "a URL in the message body"): only an absolute `http://` or `https://` URL becomes
/// a link. Detection starts at those prefixes (any letter case) at the start of a token, so `javascript:`, `data:`,
/// `file:`, app schemes such as `msgr://` and bare hosts (`www.example.com`) can never become links. A candidate runs
/// to the next whitespace (or `<`, `>`, `"`), sheds the trailing sentence punctuation and any unbalanced closing
/// bracket, and is kept only if `URL` parses it to an http(s) URL with a host (`isAllowed`). Query strings and
/// fragments are kept as written; an internationalized host is whatever Foundation's parser makes of it.
///
/// Rendering (`attributedBody`) only adds attributes over the matched ranges: the body's characters are never
/// rewritten, so Copy, quotes and the stored (encrypted) body keep the original text. Nothing here opens a URL —
/// `MessageLinkOpening` does that, only after the user taps a link, and re-checks `isAllowed` there.
enum MessageLinks {
    /// One link found in a body: where it sits in the text and the validated destination it opens.
    typealias Match = WebLinks.Match

    /// The only schemes a link may open.
    static let allowedSchemes = WebLinks.allowedSchemes

    /// Every http(s) link in `text`, in order.
    static func links(in text: String) -> [Match] {
        WebLinks.links(in: text)
    }

    /// Whether `url` may be handed to the system browser: an http(s) scheme and a non-empty host. Re-derived at the
    /// moment of opening, so a link from anywhere else is refused just the same.
    static func isAllowed(_ url: URL) -> Bool {
        WebLinks.isAllowed(url)
    }

    /// `text` with every link marked (`.link`, `linkColor`, `ConversationStyle.linkUnderline`); every character of
    /// `text` is kept as is.
    static func attributedBody(_ text: String, linkColor: Color) -> AttributedString {
        attributedBody(text, links: links(in: text), linkColor: linkColor)
    }

    /// `attributedBody(_:linkColor:)` over `links`, already found in `text` (`MessageLinkMemo`).
    static func attributedBody(_ text: String, links: [Match], linkColor: Color) -> AttributedString {
        var body = AttributedString(text)
        for match in links {
            guard let range = Range(match.range, in: body) else { continue }
            body[range].link = match.url
            body[range].swiftUI.foregroundColor = linkColor
            body[range].swiftUI.underlineStyle = ConversationStyle.linkUnderline
        }
        return body
    }

    /// The named accessibility action that opens `match` (VoiceOver's Actions rotor): "Open link " and the link's text
    /// as it appears in `text`, so every link of a body has its own label and action.
    static func accessibilityActionName(for match: Match, in text: String) -> String {
        "Open link \(text[match.range])"
    }
}

/// MSGR-21.2-IOS: one bubble's links, found once per body text. A sent bubble's body is re-evaluated every frame of
/// its entrance (the entrance look changes per frame), so scanning the text each time would put the link scan on the
/// main thread at display rate. Held by the bubble's own `@State`: it lives exactly as long as that bubble, so no body
/// text outlives the row that shows it.
@MainActor
final class MessageLinkMemo {
    private var text: String?
    private var matches: [MessageLinks.Match] = []

    /// The links of `text` (`MessageLinks.links(in:)`), scanned again only when the text changed.
    func links(in text: String) -> [MessageLinks.Match] {
        if text != self.text {
            matches = MessageLinks.links(in: text)
            self.text = text
        }
        return matches
    }
}
