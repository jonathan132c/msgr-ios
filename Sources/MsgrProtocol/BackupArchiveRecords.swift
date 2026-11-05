import Foundation
import MsgrCore

/// One line of a secure-backup archive (MSGR-9.4-IOS; the cross-client shapes of docs/secure-backups.md "Archive",
/// identical to MSGR-9.2-ANDROID's `BackupRecords`, so either client restores the other's backup).
///
/// Encoding (`line`): one JSON object, fields in the CONTRACT's order (not sorted), optional fields omitted when absent
/// (never `null`), no whitespace, `/` and non-ASCII characters unescaped — byte-for-byte the lines Android writes.
/// Decoding (`init(line:)`) is the strict schema check: a line with an unknown key, a missing required key, a value of
/// the wrong type or a header other than `v` 1 is refused (nil).
public enum BackupArchiveRecord: Equatable, Sendable {
    /// The first line: `{"v":1,"createdAt":<ms>,"tier":"free|paid"}`.
    case header(createdAt: Int64, tier: BackupTier)
    case conversation(Conversation)
    case message(Message)
    case reaction(Reaction)
    case pin(Pin)

    /// The archive format version.
    public static let version = 1

    /// `{"t":"conversation","id","kind","peerAci"?,"groupId"?,"title","pinned","muted","timerSeconds"}`.
    public struct Conversation: Equatable, Sendable {
        public static let kinds: Set<String> = ["direct", "group", "self"]
        public let id: String
        public let kind: String
        public let peerAci: String?
        public let groupId: String?
        public let title: String
        public let pinned: Bool
        /// msgr-ios keeps no per-conversation mute; always false here (documented in docs/secure-backups.md).
        public let muted: Bool
        public let timerSeconds: Int

        public init(
            id: String,
            kind: String,
            peerAci: String?,
            groupId: String?,
            title: String,
            pinned: Bool,
            muted: Bool,
            timerSeconds: Int
        ) {
            self.id = id
            self.kind = kind
            self.peerAci = peerAci
            self.groupId = groupId
            self.title = title
            self.pinned = pinned
            self.muted = muted
            self.timerSeconds = timerSeconds
        }
    }

    /// The content document's quote shape `{timestamp, authorAci, text}`.
    public struct Quote: Equatable, Sendable {
        public let timestamp: Int64
        public let authorAci: String
        public let text: String

        public init(timestamp: Int64, authorAci: String, text: String) {
            self.timestamp = timestamp
            self.authorAci = authorAci
            self.text = text
        }
    }

    /// `{"t":"message","conversationId","senderAci","timestamp","body"?,"quote"?,"status","expireTimerSeconds"?,
    /// "attachments"?}`; `attachments` in the content document's pointer shape, omitted when empty.
    public struct Message: Equatable, Sendable {
        public static let statuses: Set<String> = ["sending", "sent", "delivered", "read", "failed"]
        public let conversationId: String
        public let senderAci: String
        public let timestamp: Int64
        public let body: String?
        public let quote: Quote?
        public let status: String
        public let expireTimerSeconds: Int?
        public let attachments: [ContentDocument.Attachment]

        public init(
            conversationId: String,
            senderAci: String,
            timestamp: Int64,
            body: String?,
            quote: Quote?,
            status: String,
            expireTimerSeconds: Int?,
            attachments: [ContentDocument.Attachment]
        ) {
            self.conversationId = conversationId
            self.senderAci = senderAci
            self.timestamp = timestamp
            self.body = body
            self.quote = quote
            self.status = status
            self.expireTimerSeconds = expireTimerSeconds
            self.attachments = attachments
        }
    }

    /// `{"t":"reaction","conversationId","targetTimestamp","targetAuthorAci","authorAci","emoji"}`.
    public struct Reaction: Equatable, Sendable {
        public let conversationId: String
        public let targetTimestamp: Int64
        public let targetAuthorAci: String
        public let authorAci: String
        public let emoji: String

        public init(
            conversationId: String,
            targetTimestamp: Int64,
            targetAuthorAci: String,
            authorAci: String,
            emoji: String
        ) {
            self.conversationId = conversationId
            self.targetTimestamp = targetTimestamp
            self.targetAuthorAci = targetAuthorAci
            self.authorAci = authorAci
            self.emoji = emoji
        }
    }

    /// `{"t":"pin","conversationId","targetTimestamp","targetAuthorAci"}`, in pin order.
    public struct Pin: Equatable, Sendable {
        public let conversationId: String
        public let targetTimestamp: Int64
        public let targetAuthorAci: String

        public init(conversationId: String, targetTimestamp: Int64, targetAuthorAci: String) {
            self.conversationId = conversationId
            self.targetTimestamp = targetTimestamp
            self.targetAuthorAci = targetAuthorAci
        }
    }

    // MARK: Encoding

    /// The record as one archive line, WITHOUT the trailing newline.
    public var line: String {
        var json = OrderedJSON()
        switch self {
        case let .header(createdAt, tier):
            json.int("v", Int64(Self.version))
            json.int("createdAt", createdAt)
            json.string("tier", tier.rawValue)
        case let .conversation(record):
            json.string("t", "conversation")
            json.string("id", record.id)
            json.string("kind", record.kind)
            json.optional("peerAci", record.peerAci)
            json.optional("groupId", record.groupId)
            json.string("title", record.title)
            json.bool("pinned", record.pinned)
            json.bool("muted", record.muted)
            json.int("timerSeconds", Int64(record.timerSeconds))
        case let .message(record):
            Self.encode(record, into: &json)
        case let .reaction(record):
            json.string("t", "reaction")
            json.string("conversationId", record.conversationId)
            json.int("targetTimestamp", record.targetTimestamp)
            json.string("targetAuthorAci", record.targetAuthorAci)
            json.string("authorAci", record.authorAci)
            json.string("emoji", record.emoji)
        case let .pin(record):
            json.string("t", "pin")
            json.string("conversationId", record.conversationId)
            json.int("targetTimestamp", record.targetTimestamp)
            json.string("targetAuthorAci", record.targetAuthorAci)
        }
        return json.text
    }

    private static func encode(_ record: Message, into json: inout OrderedJSON) {
        json.string("t", "message")
        json.string("conversationId", record.conversationId)
        json.string("senderAci", record.senderAci)
        json.int("timestamp", record.timestamp)
        json.optional("body", record.body)
        if let quote = record.quote {
            var nested = OrderedJSON()
            nested.int("timestamp", quote.timestamp)
            nested.string("authorAci", quote.authorAci)
            nested.string("text", quote.text)
            json.raw("quote", nested.text)
        }
        json.string("status", record.status)
        if let timer = record.expireTimerSeconds {
            json.int("expireTimerSeconds", Int64(timer))
        }
        if !record.attachments.isEmpty {
            json.raw("attachments", "[" + record.attachments.map(pointerJSON).joined(separator: ",") + "]")
        }
    }

    /// The pointer in MSGR-9.2-ANDROID's field order: attachmentId, key, nonce, digest, size, contentType, fileName?,
    /// duration?, viewOnce, width?, height?.
    static func pointerJSON(_ pointer: ContentDocument.Attachment) -> String {
        var json = OrderedJSON()
        json.string("attachmentId", pointer.attachmentId)
        json.string("key", pointer.key.base64EncodedString())
        json.string("nonce", pointer.nonce.base64EncodedString())
        json.string("digest", pointer.digest.base64EncodedString())
        json.int("size", pointer.size)
        json.string("contentType", pointer.contentType)
        json.optional("fileName", pointer.fileName)
        if let duration = pointer.duration {
            json.int("duration", duration)
        }
        json.bool("viewOnce", pointer.viewOnce)
        if let width = pointer.width {
            json.int("width", Int64(width))
        }
        if let height = pointer.height {
            json.int("height", Int64(height))
        }
        return json.text
    }

    // MARK: Decoding

    /// The record `line` holds, or nil when it is not exactly one of the contract's shapes.
    public init?(line: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let record = BackupRecordDecoder(object).record else { return nil }
        self = record
    }
}

/// A JSON object written field by field in the caller's order.
struct OrderedJSON {
    private var fields: [String] = []

    var text: String {
        "{" + fields.joined(separator: ",") + "}"
    }

    mutating func raw(_ key: String, _ value: String) {
        fields.append(Self.quoted(key) + ":" + value)
    }

    mutating func string(_ key: String, _ value: String) {
        raw(key, Self.quoted(value))
    }

    mutating func optional(_ key: String, _ value: String?) {
        if let value {
            string(key, value)
        }
    }

    mutating func int(_ key: String, _ value: Int64) {
        raw(key, String(value))
    }

    mutating func bool(_ key: String, _ value: Bool) {
        raw(key, value ? "true" : "false")
    }

    /// `value` as a JSON string: `"` and `\` escaped, control characters as their short or `\u00XX` escapes, every
    /// other character (including `/` and non-ASCII) literal.
    static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case let control where control.value < 0x20:
                out += String(format: "\\u%04x", control.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
