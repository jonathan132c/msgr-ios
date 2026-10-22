import Foundation

/// The link-preview rules every layer applies (MSGR-5.13-IOS; docs/content-schema.md's `linkPreview`): which URL a
/// draft may preview, whether a preview belongs to its message, which hosts the sender's metadata fetch may never
/// reach, and how fetched or received metadata becomes inert, bounded plain text. Pure values: no network, no logging.
///
/// Invariants:
/// - Only the FIRST https link of a body (`WebLinks`, the same detection that makes a link tappable) is offered for a
///   preview; an http link is never fetched.
/// - A preview belongs to its message only when its `url` is, character for character, one of the body's links
///   (`previewURLMatchesBody`). Both the send path and the receive path check it: a preview that fails is dropped and
///   the text is kept.
/// - A host that names this device, a private, link-local, shared or multicast network, or an address in a
///   non-canonical numeric form is refused BEFORE any connection (`isRefusedHost`); the fetcher re-checks every
///   redirect hop.
/// - HTML ingestion strips tags and decodes entities once. Later draft/wire/store/render boundaries bound the
///   resulting plain text without interpreting it as HTML again; controls, hidden characters and excessive length
///   are still removed. Cards render every metadata string verbatim, including literal angle brackets.
public enum LinkPreviewRules {
    /// The longest title a card shows or a sender sends, in characters.
    public static let maxTitleLength = 200
    /// The longest description a card shows or a sender sends, in characters.
    public static let maxDescriptionLength = 300
    /// The longest preview URL a document may carry, in UTF-8 bytes (longer is refused, never truncated).
    public static let maxURLLength = 2048
    /// The fetch's overall time budget (the sender's Generate preview), in seconds.
    public static let fetchTimeoutSeconds = 10
    /// The most redirects one fetch (the page or its image) follows.
    public static let maxRedirects = 3
    /// The largest HTML document read, in bytes (1 MiB).
    public static let maxHTMLBytes = 1 << 20
    /// The largest raster thumbnail read, in bytes (5 MiB).
    public static let maxImageBytes = 5 << 20
    /// The longest side, in pixels, a thumbnail is re-encoded to before it is sealed and sent.
    public static let maxThumbnailPixel = 1024

    // MARK: - URLs

    /// The first https link of `body`, or nil when it has none.
    public static func firstHTTPSURL(in body: String) -> URL? {
        WebLinks.links(in: body).first { $0.url.scheme?.lowercased() == "https" }?.url
    }

    /// Whether `url` is exactly one of `body`'s links and an https one within `maxURLLength`.
    public static func previewURLMatchesBody(url: String, body: String) -> Bool {
        guard url.utf8.count <= maxURLLength,
              let parsed = URL(string: url), parsed.scheme?.lowercased() == "https"
        else { return false }
        return WebLinks.links(in: body).contains { $0.url.absoluteString == url }
    }

    /// The hostname a card shows for `url` (lowercased, without a leading `www.`), or nil when it has none.
    public static func displayHost(_ url: String) -> String? {
        guard let host = URL(string: url)?.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") && host.count > 4 ? String(host.dropFirst(4)) : host
    }

    /// Whether the sender's fetch may request `url`: https, a host, no user info, the default or an explicit port, and
    /// a host `isRefusedHost` does not refuse.
    public static func isFetchable(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host(percentEncoded: false), !host.isEmpty
        else { return false }
        return !isRefusedHost(host)
    }

    // MARK: - Hosts

    /// Whether a fetch must never connect to `host`: `localhost` (and `*.localhost`, `*.local`), a bare or numeric
    /// name no public site uses, or a literal IPv4 / IPv6 address in a loopback, private, link-local, shared (CGNAT),
    /// multicast, unspecified or reserved range (an IPv4-mapped IPv6 address is judged as its IPv4).
    public static func isRefusedHost(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") {
            name = String(name.dropFirst().dropLast())
        }
        while name.hasSuffix(".") {
            name.removeLast()
        }
        guard !name.isEmpty else { return true }
        let localSuffixes = [".localhost", ".local", ".internal", ".home.arpa"]
        if name == "localhost" || localSuffixes.contains(where: { name.hasSuffix($0) }) {
            return true
        }
        if name.contains(":") {
            return isRefusedIPv6(name)
        }
        if let octets = ipv4Octets(name) {
            return isRefusedIPv4(octets)
        }
        // A name of digits, dots and hex markers only (`2130706433`, `0x7f.1`, `017700000001`) is a numeric address
        // in a form `inet_aton` would still resolve; a single label has no public DNS name. Refuse both.
        let numeric = name.allSatisfy { $0.isHexDigit || $0 == "." || $0 == "x" }
        return (numeric && name.first?.isNumber == true) || !name.contains(".")
    }

    /// The four octets of a canonical dotted-quad, or nil.
    static func ipv4Octets(_ name: String) -> [UInt8]? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  let value = UInt8(part)
            else { return nil }
            octets.append(value)
        }
        return octets
    }

    static func isRefusedIPv4(_ octets: [UInt8]) -> Bool {
        let first = octets[0]
        let second = octets[1]
        switch first {
        case 0, 10, 127: return true
        case 100: return (64 ... 127).contains(second)
        case 169: return second == 254
        case 172: return (16 ... 31).contains(second)
        case 192: return second == 168 || (second == 0 && octets[2] == 0) || (second == 0 && octets[2] == 2)
        case 198: return second == 18 || second == 19 || (second == 51 && octets[2] == 100)
        case 203: return second == 0 && octets[2] == 113
        default: return first >= 224
        }
    }

    static func isRefusedIPv6(_ name: String) -> Bool {
        let address = name.split(separator: "%").first.map(String.init) ?? name
        guard let groups = ipv6Groups(address) else { return true }
        let mapped = groups.prefix(5).allSatisfy { $0 == 0 } && groups[5] == 0xFFFF
        let compatible = groups.prefix(6).allSatisfy { $0 == 0 }
        if mapped || compatible {
            return isRefusedIPv4([
                UInt8(groups[6] >> 8), UInt8(groups[6] & 0xFF),
                UInt8(groups[7] >> 8), UInt8(groups[7] & 0xFF),
            ])
        }
        let first = groups[0]
        if groups.allSatisfy({ $0 == 0 }) {
            return true
        }
        if groups.dropLast().allSatisfy({ $0 == 0 }), groups[7] == 1 {
            return true
        }
        return first & 0xFE00 == 0xFC00 // unique local fc00::/7
            || first & 0xFFC0 == 0xFE80 // link-local fe80::/10
            || first & 0xFFC0 == 0xFEC0 // site-local fec0::/10
            || first & 0xFF00 == 0xFF00 // multicast ff00::/8
            || first == 0x2001 && groups[1] == 0x0DB8 // documentation 2001:db8::/32
            || first == 0x0064 && groups[1] == 0xFF9B // NAT64 64:ff9b::/96 (embeds an IPv4)
    }

    /// The eight 16-bit groups of an IPv6 literal (with at most one `::`), or nil when it is not one.
    private static func ipv6Groups(_ address: String) -> [UInt16]? {
        var address = address
        if address.contains(".") {
            guard let colon = address.lastIndex(of: ":"),
                  let octets = ipv4Octets(String(address[address.index(after: colon)...])) else { return nil }
            let high = UInt16(octets[0]) << 8 | UInt16(octets[1])
            let low = UInt16(octets[2]) << 8 | UInt16(octets[3])
            address = String(address[...colon]) + String(high, radix: 16) + ":" + String(low, radix: 16)
        }
        let halves = address.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func parse(_ part: String) -> [UInt16]? {
            guard !part.isEmpty else { return [] }
            var groups: [UInt16] = []
            for piece in part.split(separator: ":", omittingEmptySubsequences: false) {
                guard !piece.isEmpty, piece.count <= 4, let value = UInt16(piece, radix: 16) else { return nil }
                groups.append(value)
            }
            return groups
        }
        guard let head = parse(halves[0]) else { return nil }
        if halves.count == 1 {
            return head.count == 8 ? head : nil
        }
        guard let tail = parse(halves[1]), head.count + tail.count < 8 else { return nil }
        return head + Array(repeating: 0, count: 8 - head.count - tail.count) + tail
    }

    // MARK: - Text

    /// `raw` as a card title: inert plain text, at most `maxTitleLength` characters; nil when nothing is left.
    public static func sanitizedTitle(_ raw: String?) -> String? {
        sanitize(raw, maxLength: maxTitleLength)
    }

    /// `raw` as a card description: inert plain text, at most `maxDescriptionLength` characters; nil when nothing is
    /// left.
    public static func sanitizedDescription(_ raw: String?) -> String? {
        sanitize(raw, maxLength: maxDescriptionLength)
    }

    /// Already-plain metadata at an untrusted draft/wire/store boundary: preserve literal text, remove hidden
    /// characters, collapse whitespace and enforce the same title cap. Never decode entities or parse tags again.
    public static func boundedTitle(_ text: String?) -> String? {
        boundedPlainText(text, maxLength: maxTitleLength)
    }

    /// The description equivalent of `boundedTitle`.
    public static func boundedDescription(_ text: String?) -> String? {
        boundedPlainText(text, maxLength: maxDescriptionLength)
    }

    /// HTML metadata ingestion only: strip tags and decode entities once, then apply the plain-text bounds.
    public static func sanitize(_ raw: String?, maxLength: Int) -> String? {
        guard let raw else { return nil }
        return boundedPlainText(decodeEntities(stripTags(raw)), maxLength: maxLength)
    }

    private static func boundedPlainText(_ raw: String?, maxLength: Int) -> String? {
        guard let raw, maxLength > 0 else { return nil }
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !scalars.isEmpty
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator:
                continue
            default:
                break
            }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        let text = String(scalars)
        guard !text.isEmpty else { return nil }
        guard text.count > maxLength else { return text }
        let cut = text.prefix(maxLength - 1).trimmingCharacters(in: .whitespaces)
        return cut + "…"
    }

    /// `text` without anything between `<` and the next `>` (an unclosed `<` drops the rest).
    static func stripTags(_ text: String) -> String {
        var result = ""
        var inTag = false
        for character in text {
            if inTag {
                if character == ">" {
                    inTag = false
                    result.append(" ")
                }
            } else if character == "<" {
                inTag = true
            } else {
                result.append(character)
            }
        }
        return result
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "#39": "'",
    ]

    /// Decodes `&amp;`-style named entities and decimal / hex character references; anything else is left as written
    /// (it is plain text either way). A decoded `<` stays a character: tags were stripped before.
    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                result.append(text[index])
                index = text.index(after: index)
                continue
            }
            let name = String(text[text.index(after: index) ..< semicolon]).lowercased()
            if let decoded = decodeEntity(name) {
                result += decoded
                index = text.index(after: semicolon)
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result
    }

    private static func decodeEntity(_ name: String) -> String? {
        if let named = namedEntities[name] {
            return named
        }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let value = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
        guard let value, let scalar = Unicode.Scalar(value) else { return nil }
        return String(Character(scalar))
    }
}
