import CoreFoundation
import Foundation
import MsgrCore

/// The strict schema check behind `BackupArchiveRecord(line:)`: exactly the contract's keys, each of its type.
struct BackupRecordDecoder {
    private static let headerKeys: Set<String> = ["v", "createdAt", "tier"]
    private static let conversationKeys: Set<String> = [
        "t", "id", "kind", "peerAci", "groupId", "title", "pinned", "muted", "timerSeconds",
    ]
    private static let messageKeys: Set<String> = [
        "t", "conversationId", "senderAci", "timestamp", "body", "quote", "status", "expireTimerSeconds", "attachments",
    ]
    private static let quoteKeys: Set<String> = ["timestamp", "authorAci", "text"]
    private static let reactionKeys: Set<String> = [
        "t", "conversationId", "targetTimestamp", "targetAuthorAci", "authorAci", "emoji",
    ]
    private static let pinKeys: Set<String> = ["t", "conversationId", "targetTimestamp", "targetAuthorAci"]
    private static let pointerKeys: Set<String> = [
        "attachmentId", "key", "nonce", "digest", "size", "contentType", "fileName", "duration", "viewOnce", "width",
        "height",
    ]

    private let object: [String: Any]

    init(_ object: [String: Any]) {
        self.object = object
    }

    var record: BackupArchiveRecord? {
        guard let type = object["t"] else { return header }
        switch type as? String {
        case "conversation"?: return conversation
        case "message"?: return message
        case "reaction"?: return reaction
        case "pin"?: return pin
        default: return nil
        }
    }

    private func only(_ allowed: Set<String>) -> Bool {
        Set(object.keys).isSubset(of: allowed)
    }

    private var header: BackupArchiveRecord? {
        guard only(Self.headerKeys), Self.int(object["v"]) == Int64(BackupArchiveRecord.version),
              let createdAt = Self.int(object["createdAt"]),
              let tier = (object["tier"] as? String).flatMap(BackupTier.init(rawValue:))
        else { return nil }
        return .header(createdAt: createdAt, tier: tier)
    }

    private var conversation: BackupArchiveRecord? {
        guard only(Self.conversationKeys),
              let id = object["id"] as? String,
              let kind = object["kind"] as? String, BackupArchiveRecord.Conversation.kinds.contains(kind),
              let peerAci = Self.optionalString(object, "peerAci"),
              let groupId = Self.optionalString(object, "groupId"),
              let title = object["title"] as? String,
              let pinned = Self.bool(object["pinned"]),
              let muted = Self.bool(object["muted"]),
              let timer = Self.int(object["timerSeconds"]), timer >= 0, timer <= Int64(Int32.max)
        else { return nil }
        return .conversation(.init(
            id: id,
            kind: kind,
            peerAci: peerAci.value,
            groupId: groupId.value,
            title: title,
            pinned: pinned,
            muted: muted,
            timerSeconds: Int(timer)
        ))
    }

    private var message: BackupArchiveRecord? {
        guard only(Self.messageKeys),
              let conversationId = object["conversationId"] as? String,
              let senderAci = object["senderAci"] as? String,
              let timestamp = Self.int(object["timestamp"]),
              let body = Self.optionalString(object, "body"),
              let status = object["status"] as? String, BackupArchiveRecord.Message.statuses.contains(status)
        else { return nil }
        var quote: BackupArchiveRecord.Quote?
        if let raw = object["quote"] {
            guard let value = Self.quote(raw) else { return nil }
            quote = value
        }
        var timer: Int?
        if let raw = object["expireTimerSeconds"] {
            guard let value = Self.int(raw), value >= 0, value <= Int64(Int32.max) else { return nil }
            timer = Int(value)
        }
        var attachments: [ContentDocument.Attachment] = []
        if let raw = object["attachments"] {
            guard let list = raw as? [Any], !list.isEmpty else { return nil }
            for item in list {
                guard let pointer = Self.pointer(item) else { return nil }
                attachments.append(pointer)
            }
        }
        return .message(.init(
            conversationId: conversationId,
            senderAci: senderAci,
            timestamp: timestamp,
            body: body.value,
            quote: quote,
            status: status,
            expireTimerSeconds: timer,
            attachments: attachments
        ))
    }

    private var reaction: BackupArchiveRecord? {
        guard only(Self.reactionKeys),
              let conversationId = object["conversationId"] as? String,
              let targetTimestamp = Self.int(object["targetTimestamp"]),
              let targetAuthorAci = object["targetAuthorAci"] as? String,
              let authorAci = object["authorAci"] as? String,
              let emoji = object["emoji"] as? String, !emoji.isEmpty
        else { return nil }
        return .reaction(.init(
            conversationId: conversationId,
            targetTimestamp: targetTimestamp,
            targetAuthorAci: targetAuthorAci,
            authorAci: authorAci,
            emoji: emoji
        ))
    }

    private var pin: BackupArchiveRecord? {
        guard only(Self.pinKeys),
              let conversationId = object["conversationId"] as? String,
              let targetTimestamp = Self.int(object["targetTimestamp"]),
              let targetAuthorAci = object["targetAuthorAci"] as? String
        else { return nil }
        return .pin(.init(
            conversationId: conversationId,
            targetTimestamp: targetTimestamp,
            targetAuthorAci: targetAuthorAci
        ))
    }

    // MARK: Values

    /// An optional string field: absent is `value` nil; present but not a string refuses (nil).
    private struct OptionalString {
        let value: String?
    }

    private static func optionalString(_ object: [String: Any], _ key: String) -> OptionalString? {
        guard let raw = object[key] else { return OptionalString(value: nil) }
        guard let string = raw as? String else { return nil }
        return OptionalString(value: string)
    }

    private static func quote(_ raw: Any) -> BackupArchiveRecord.Quote? {
        guard let object = raw as? [String: Any], Set(object.keys).isSubset(of: quoteKeys),
              let timestamp = int(object["timestamp"]),
              let author = object["authorAci"] as? String,
              let text = object["text"] as? String
        else { return nil }
        return BackupArchiveRecord.Quote(timestamp: timestamp, authorAci: author, text: text)
    }

    /// One pointer in the content document's shape, validated like a received attachment (`AttachmentWire`).
    private static func pointer(_ raw: Any) -> ContentDocument.Attachment? {
        guard let object = raw as? [String: Any], Set(object.keys).isSubset(of: pointerKeys),
              bool(object["viewOnce"]) != nil,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let wire = try? JSONDecoder().decode(AttachmentWire.self, from: data)
        else { return nil }
        return wire.attachment
    }

    /// A JSON integer (never a boolean, never a fraction).
    static func int(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, !isBoolean(number), !CFNumberIsFloatType(number) else { return nil }
        return number.int64Value
    }

    /// A JSON boolean (never a number).
    static func bool(_ raw: Any?) -> Bool? {
        guard let number = raw as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
