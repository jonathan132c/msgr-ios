import Foundation
import MsgrCore

public extension ContentDocument {
    /// A text's optional link-preview card (MSGR-5.13-IOS; docs/content-schema.md, the shape MSGR-5.12-ANDROID
    /// mirrors): `"linkPreview":{"url":"https://…","title":"…","description":"…","image":{<attachment pointer>}}` on a
    /// `text` document. An optional FIELD, not a new kind: a client that predates it ignores it and shows the text.
    ///
    /// Invariants:
    /// - `url` is required and must be, character for character, one of the body's https links
    ///   (`LinkPreviewRules.previewURLMatchesBody`); the sender drops a preview that is not, the receiver discards one.
    /// - `title` and `description` are optional, already-sanitized plain text (`LinkPreviewRules`); absent fields are
    ///   omitted, never `null`.
    /// - `image` is the existing encrypted attachment pointer (`Attachment`: key, nonce and digest of the chunked-AEAD
    ///   ciphertext in the object store) of the sender's stripped, re-encoded thumbnail — never a remote URL; a
    ///   receiver downloads it like any attachment and never contacts the linked site.
    /// - Decoding is tolerant: a `linkPreview` that is not an object, has no usable `url`, or carries mistyped fields
    ///   never costs the text — the text decodes, with the preview (or only its bad field / image) dropped.
    struct LinkPreview: Equatable, Sendable {
        public let url: String
        public let title: String?
        public let description: String?
        public let image: Attachment?

        public init(url: String, title: String? = nil, description: String? = nil, image: Attachment? = nil) {
            self.url = url
            self.title = title
            self.description = description
            self.image = image
        }

        /// This preview without its image (an own-device copy, or a thumbnail that could not be uploaded).
        public var withoutImage: LinkPreview {
            LinkPreview(url: url, title: title, description: description, image: nil)
        }
    }
}

/// `ContentDocument.LinkPreview`'s JSON shape. Every field is read on its own and a mistyped one is ignored, so the
/// whole object decodes to nil only when it is not an object or has no string `url`; `image` reuses `AttachmentWire`.
struct LinkPreviewWire: Codable {
    var url: String?
    var title: String?
    var description: String?
    var image: AttachmentWire?

    private enum CodingKeys: String, CodingKey {
        case url
        case title
        case description
        case image
    }

    init(_ preview: ContentDocument.LinkPreview) {
        url = preview.url
        title = preview.title
        description = preview.description
        image = preview.image.map(AttachmentWire.init)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try? container.decodeIfPresent(String.self, forKey: .url)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        description = try? container.decodeIfPresent(String.self, forKey: .description)
        image = try? container.decodeIfPresent(AttachmentWire.self, forKey: .image)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(image, forKey: .image)
    }

    /// The preview, or nil without an https `url` of at most `LinkPreviewRules.maxURLLength` bytes. An out-of-shape
    /// image pointer drops only the image; plain title/description are bounded again; a peer is not trusted
    /// to enforce limits or remove hidden characters.
    var preview: ContentDocument.LinkPreview? {
        guard let url, url.utf8.count <= LinkPreviewRules.maxURLLength,
              let parsed = URL(string: url), parsed.scheme?.lowercased() == "https"
        else { return nil }
        let pointer = image?.attachment.flatMap { $0.viewOnce ? nil : $0 }
        return ContentDocument.LinkPreview(
            url: url,
            title: LinkPreviewRules.boundedTitle(title),
            description: LinkPreviewRules.boundedDescription(description),
            image: pointer
        )
    }
}

/// A `linkPreview` value that decodes to nil instead of failing the document when it is not an object (MSGR-5.13-IOS):
/// a malformed preview never turns a readable text into `.unsupported`.
struct LenientLinkPreview: Codable {
    let wire: LinkPreviewWire?

    init(_ preview: ContentDocument.LinkPreview) {
        wire = LinkPreviewWire(preview)
    }

    init(from decoder: any Decoder) throws {
        wire = try? LinkPreviewWire(from: decoder)
    }

    func encode(to encoder: any Encoder) throws {
        try wire.encode(to: encoder)
    }
}

extension ContentDocument {
    /// A string field that decodes to nil instead of failing when it holds another JSON type, so a malformed
    /// optional field (a number where a base64 string belongs) never turns a readable text into `.unsupported`.
    /// (Moved out of ContentDocument.swift by MSGR-5.13-IOS, for its length limit.)
    struct LenientString: Codable {
        let value: String?

        init(_ value: String) {
            self.value = value
        }

        init(from decoder: any Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }
}
