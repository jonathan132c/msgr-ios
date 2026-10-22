import Foundation
import MsgrCore

/// The metadata a link-preview fetch reads out of an HTML document (MSGR-5.13-IOS): the page is untrusted TEXT. A small
/// scanner looks only at `<meta …>` tags (`og:title`, `og:description`, `og:image`, `twitter:*`, `description`) and
/// the first `<title>` — nothing is executed, rendered, loaded or followed here; the image URL is only returned for
/// the fetcher to re-validate. Pure: no network, no logging.
enum LinkPreviewHTML {
    struct Metadata: Equatable {
        var title: String?
        var description: String?
        var imageURL: URL?
    }

    /// The sanitized title and description of `html` and its https image URL resolved against `pageURL`; title and
    /// description nil when absent or blank.
    static func metadata(in html: String, pageURL: URL) -> Metadata {
        var properties: [String: String] = [:]
        for tag in tags(named: "meta", in: html) {
            let found = attributes(of: tag)
            guard let key = (found["property"] ?? found["name"])?.lowercased(),
                  let content = found["content"], properties[key] == nil
            else { continue }
            properties[key] = content
        }
        let title = properties["og:title"] ?? properties["twitter:title"] ?? titleElement(in: html)
        let description = properties["og:description"] ?? properties["twitter:description"]
            ?? properties["description"]
        let rawImage = properties["og:image"] ?? properties["og:image:url"] ?? properties["twitter:image"]
        return Metadata(
            title: LinkPreviewRules.sanitizedTitle(title),
            description: LinkPreviewRules.sanitizedDescription(description),
            imageURL: rawImage.flatMap { imageURL($0, pageURL: pageURL) }
        )
    }

    /// `raw` resolved against `pageURL`, when the result is a fetchable https URL.
    static func imageURL(_ raw: String, pageURL: URL) -> URL? {
        let decoded = LinkPreviewRules.decodeEntities(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = URL(string: decoded, relativeTo: pageURL)?.absoluteURL,
              LinkPreviewRules.isFetchable(url)
        else { return nil }
        return url
    }

    /// Every `<name …>` start tag's inside (between the name and `>`), case-insensitively, in order.
    static func tags(named name: String, in html: String) -> [Substring] {
        var found: [Substring] = []
        var searchStart = html.startIndex
        let opener = "<" + name
        while let range = html.range(of: opener, options: .caseInsensitive, range: searchStart ..< html.endIndex) {
            guard range.upperBound < html.endIndex else { break }
            let next = html[range.upperBound]
            guard next.isWhitespace || next == "/" || next == ">" else {
                searchStart = range.upperBound
                continue
            }
            guard let close = tagEnd(in: html, from: range.upperBound) else { break }
            found.append(html[range.upperBound ..< close])
            searchStart = html.index(after: close)
        }
        return found
    }

    /// A delimiter inside a quoted value is text, not the end of the start tag.
    private static func tagEnd(in html: String, from start: String.Index) -> String.Index? {
        var quote: Character?
        var index = start
        while index < html.endIndex {
            let value = html[index]
            if let active = quote {
                if value == active {
                    quote = nil
                }
            } else if value == "\"" || value == "'" {
                quote = value
            } else if value == ">" {
                return index
            }
            index = html.index(after: index)
        }
        return nil
    }

    /// The attributes of a tag's inside: `name="value"`, `name='value'` or `name=value`, names lowercased, entities
    /// left for the sanitizer.
    static func attributes(of tag: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var index = tag.startIndex
        while index < tag.endIndex {
            while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" {
                index = tag.index(after: index)
            }
            let nameStart = index
            while index < tag.endIndex, !tag[index].isWhitespace, tag[index] != "=", tag[index] != "/" {
                index = tag.index(after: index)
            }
            let name = tag[nameStart ..< index].lowercased()
            while index < tag.endIndex, tag[index].isWhitespace {
                index = tag.index(after: index)
            }
            // Either a name was read (progress) or the scan stopped on `=` (consumed below): never a stuck index.
            guard index < tag.endIndex, tag[index] == "=" else { continue }
            index = tag.index(after: index)
            while index < tag.endIndex, tag[index].isWhitespace {
                index = tag.index(after: index)
            }
            let (value, end) = attributeValue(in: tag, from: index)
            index = end
            if !name.isEmpty, result[name] == nil {
                result[name] = value
            }
        }
        return result
    }

    private static func attributeValue(in tag: Substring, from start: String.Index) -> (String, String.Index) {
        guard start < tag.endIndex else { return ("", start) }
        let quote = tag[start]
        if quote == "\"" || quote == "'" {
            let valueStart = tag.index(after: start)
            let close = tag[valueStart...].firstIndex(of: quote) ?? tag.endIndex
            let after = close < tag.endIndex ? tag.index(after: close) : close
            return (String(tag[valueStart ..< close]), after)
        }
        var end = start
        while end < tag.endIndex, !tag[end].isWhitespace {
            end = tag.index(after: end)
        }
        return (String(tag[start ..< end]), end)
    }

    /// The text of the first `<title>…</title>`, or nil.
    private static func titleElement(in html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let openEnd = html[open.upperBound...].firstIndex(of: ">"),
              let close = html.range(
                  of: "</title",
                  options: .caseInsensitive,
                  range: html.index(after: openEnd) ..< html.endIndex
              )
        else { return nil }
        return String(html[html.index(after: openEnd) ..< close.lowerBound])
    }
}
