import Foundation
import MsgrCore
import MsgrStorage

public extension ContentDocument {
    /// Story text uses the shared cross-client background/font vocabulary, not arbitrary UI colors or fonts.
    struct StoryText: Codable, Equatable, Sendable {
        public let body: String
        public let background: String
        public let font: String

        public init(body: String, background: String, font: String) {
            self.body = body
            self.background = background
            self.font = font
        }
    }

    /// Exactly one of text/attachment; optional present values must be correctly typed, never null.
    struct Story: Equatable, Sendable {
        public let timestamp: Int64
        public let text: StoryText?
        public let attachment: Attachment?
        public let caption: String?
        public let linkURL: String?
        public let groupId: String?

        public init?(
            timestamp: Int64, text: StoryText? = nil, attachment: Attachment? = nil,
            caption: String? = nil, linkURL: String? = nil, groupId: String? = nil
        ) {
            guard timestamp >= 0, (text == nil) != (attachment == nil) else { return nil }
            if let text, !StoryRules.backgrounds.contains(text.background) || !StoryRules.fonts.contains(text.font) {
                return nil
            }
            if let attachment, AttachmentWire(attachment).attachment == nil {
                return nil
            }
            if let width = attachment?.width, width <= 0 {
                return nil
            }
            if let height = attachment?.height, height <= 0 {
                return nil
            }
            if let linkURL, !StoryRules.isSecureLink(linkURL) {
                return nil
            }
            if let groupId, UUID(uuidString: groupId) == nil {
                return nil
            }
            self.timestamp = timestamp
            self.text = text
            self.attachment = attachment
            self.caption = caption
            self.linkURL = linkURL
            self.groupId = groupId?.lowercased()
        }

        var storedContent: NewStory {
            NewStory(
                timestamp: timestamp,
                groupId: groupId,
                body: text?.body,
                background: text?.background,
                font: text?.font,
                attachmentJSON: attachment.map { Self.pointerJSON($0) },
                caption: caption,
                linkURL: linkURL
            )
        }

        /// Android's committed vector order is a wire contract, like nicknameSync. Existing kinds stay sorted.
        func encoded() -> Data {
            var fields = [#""v":1"#, #""kind":"story""#, #""timestamp":\#(timestamp)"#]
            if let text {
                let value = #""text":{"body":\#(Self.json(text.body)),"#
                    + #""background":\#(Self.json(text.background)),"font":\#(Self.json(text.font))}"#
                fields.append(value)
            }
            if let attachment {
                fields.append(#""attachment":\#(Self.pointerJSON(attachment))"#)
            }
            if let caption {
                fields.append(#""caption":\#(Self.json(caption))"#)
            }
            if let linkURL {
                fields.append(#""link":{"url":\#(Self.json(linkURL))}"#)
            }
            if let groupId {
                fields.append(#""groupId":\#(Self.json(groupId))"#)
            }
            return Data(("{" + fields.joined(separator: ",") + "}").utf8)
        }

        private static func json(_ value: some Encodable) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
                preconditionFailure("a story value failed to encode")
            }
            return text
        }

        private static func pointerJSON(_ file: Attachment) -> String {
            var fields = [
                #""attachmentId":\#(json(file.attachmentId))"#,
                #""key":\#(json(file.key.base64EncodedString()))"#,
                #""nonce":\#(json(file.nonce.base64EncodedString()))"#,
                #""digest":\#(json(file.digest.base64EncodedString()))"#,
                #""size":\#(file.size)"#,
                #""contentType":\#(json(file.contentType))"#,
                #""viewOnce":\#(file.viewOnce ? "true" : "false")"#,
            ]
            if let width = file.width {
                fields.append(#""width":\#(width)"#)
            }
            if let height = file.height {
                fields.append(#""height":\#(height)"#)
            }
            if let duration = file.duration {
                fields.append(#""duration":\#(duration)"#)
            }
            if let fileName = file.fileName {
                fields.append(#""fileName":\#(json(fileName))"#)
            }
            return "{" + fields.joined(separator: ",") + "}"
        }
    }
}

public extension ContentDocument {
    /// A stored story's remote pointer (`StoryRecord.content.attachmentJSON`) read back for the viewer's download
    /// (MSGR-23.12-IOS); nil when it is not a well-formed attachment pointer.
    static func storyAttachment(pointerJSON: String) -> Attachment? {
        (try? JSONDecoder().decode(AttachmentWire.self, from: Data(pointerJSON.utf8)))?.attachment
    }
}

extension ContentDocument {
    struct StoryHeader: Decodable {
        let kind: String?
        let timestamp: Int64?
    }

    static func decodeStory(_ data: Data, timestamp: Int64?) -> ContentDocument {
        guard let wire = try? JSONDecoder().decode(StoryWire.self, from: data), let story = wire.story else {
            return .unsupported(timestamp: timestamp)
        }
        return .story(story)
    }
}

/// Unlike lenient preview metadata, malformed story metadata invalidates the whole document.
private struct StoryWire: Decodable {
    let v: Int
    let kind: String
    let timestamp: Int64
    let text: ContentDocument.StoryText?
    let attachment: AttachmentWire?
    let caption: String?
    let link: Link?
    let groupId: String?

    struct Link: Decodable { let url: String }
    enum CodingKeys: String, CodingKey { case v, kind, timestamp, text, attachment, caption, link, groupId }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        v = try container.decode(Int.self, forKey: .v)
        kind = try container.decode(String.self, forKey: .kind)
        timestamp = try container.decode(Int64.self, forKey: .timestamp)
        text = try Self.optional(ContentDocument.StoryText.self, .text, in: container)
        attachment = try Self.optional(StoryPointer.self, .attachment, in: container)?.wire
        caption = try Self.optional(String.self, .caption, in: container)
        link = try Self.optional(Link.self, .link, in: container)
        groupId = try Self.optional(String.self, .groupId, in: container)
    }

    private static func optional<T: Decodable>(
        _ type: T.Type, _ key: CodingKeys, in container: KeyedDecodingContainer<CodingKeys>
    ) throws -> T? {
        container.contains(key) ? try container.decode(type, forKey: key) : nil
    }

    var story: ContentDocument.Story? {
        guard v == 1, kind == "story", (text == nil) != (attachment == nil) else { return nil }
        if let attachment, attachment.attachment == nil {
            return nil
        }
        return ContentDocument.Story(
            timestamp: timestamp,
            text: text,
            attachment: attachment?.attachment,
            caption: caption,
            linkURL: link?.url,
            groupId: groupId
        )
    }
}

/// Keep ordinary attachment decoding unchanged; a story additionally refuses null optional pointer metadata.
private struct StoryPointer: Decodable {
    let wire: AttachmentWire
    enum CodingKeys: String, CodingKey { case width, height, duration, fileName }

    init(from decoder: any Decoder) throws {
        wire = try AttachmentWire(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.width) {
            _ = try container.decode(Int.self, forKey: .width)
        }
        if container.contains(.height) {
            _ = try container.decode(Int.self, forKey: .height)
        }
        if container.contains(.duration) {
            _ = try container.decode(Int64.self, forKey: .duration)
        }
        if container.contains(.fileName) {
            _ = try container.decode(String.self, forKey: .fileName)
        }
    }
}
