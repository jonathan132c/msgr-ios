import Foundation
import GRDB
import MsgrCore

/// What a story shows as a reply's quote (MSGR-23.6-IOS): a text story's first line, or that it was a photo / video.
public enum StoryExcerpt: Equatable, Sendable {
    case text(String)
    case photo
    case video
}

/// The story a reply text or a story reaction names, as the conversation screen gets it (MSGR-23.6-IOS). Carries no
/// aci: `excerpt` is nil when this device never held the story, and `expiresAt` (ms-epoch) is the story's own expiry
/// (the stored story's, else its timestamp + 24 h) — at or after it the author's side reads "Story no longer
/// available".
public struct StoryReplyPreview: Equatable, Sendable {
    public let excerpt: StoryExcerpt?
    public let expiresAt: Int64

    public init(excerpt: StoryExcerpt?, expiresAt: Int64) {
        self.excerpt = excerpt
        self.expiresAt = expiresAt
    }

    /// Whether the story is still up at `now` (ms-epoch): strictly before its expiry.
    public func isAvailable(at now: Int64) -> Bool {
        now < expiresAt
    }
}

/// MSGR-23.6-IOS: story replies and story reactions in the 1:1 conversation (v22_story_replies). The story a row names
/// is resolved ONCE, in the writing transaction, from the `stories` table (it expires and is deleted later): its
/// excerpt and its expiry go on the row (`story_kind`, `story_excerpt`, `story_expires_at`) next to its identity
/// (`story_author_aci`, `story_timestamp`). Nothing here logs; no aci reaches `ConversationSnapshot`.
public extension MessageStore {
    /// The direct conversation with `authorAci` for a reply or reaction to their story: the existing one, else a new,
    /// accepted one (this account's first write to them, as `ConversationStore.openOrCreateDirectConversation`).
    func storyConversation(authorAci: String) throws(MsgrStorageError) -> String {
        try ConversationStore(database: database).openOrCreateDirectConversation(aci: authorAci)
    }

    /// Inserts a pending outgoing reply `body` to `story` (its author's aci and timestamp) and returns its id and the
    /// conversation timer it was stored with, in ONE transaction (as `insertOutgoingText`).
    func insertOutgoingStoryReply(
        conversationID: String,
        body: String,
        timestamp: Int64,
        story: InteractionTarget
    ) throws(MsgrStorageError) -> OutgoingInsert {
        let id = UUID().uuidString.lowercased()
        let timer: Int? = try write { db in
            guard try Self.conversationExists(db, conversationID) else { throw MsgrStorageError.conversationNotFound }
            let timer = try Self.timerSeconds(db, conversationID)
            try Self.insert(
                db,
                NewMessage(
                    id: id, conversationID: conversationID, timestamp: timestamp, body: body, direction: .outgoing,
                    expireTimerSeconds: timer,
                    expiresAt: ExpiryRule.outgoingExpiry(sentAt: Self.date(timestamp), timerSeconds: timer)
                        .map(Self.milliseconds)
                ),
                senderDeviceId: nil,
                conversationTimer: timer
            )
            try Self.setStory(db, messageID: id, story)
            return timer
        }
        return OutgoingInsert(id: id, timerSeconds: timer)
    }

    /// Records this account's reaction `emoji` to `story` as an outgoing Story reaction row ("You reacted ❤️ to
    /// <Name>'s story") and returns its id.
    @discardableResult
    func recordOwnStoryReaction(
        conversationID: String,
        story: InteractionTarget,
        emoji: String,
        timestamp: Int64
    ) throws(MsgrStorageError) -> String {
        try write { db in
            guard try Self.conversationExists(db, conversationID) else { throw MsgrStorageError.conversationNotFound }
            return try Self.insertStoryReaction(
                db, conversationID: conversationID, story: story, emoji: emoji, timestamp: timestamp,
                direction: .outgoing, senderAci: nil, guid: nil, senderDeviceId: nil
            )
        }
    }
}

extension MessageStore {
    /// `apply`'s `.storyReaction`: an incoming Story reaction row ("<Name> reacted ❤️ to your story") in the sender's
    /// direct conversation (created, as a message request, when absent). The emoji was validated by the content
    /// parser (`ReactionEmoji`). No unread bump, like every system row.
    static func applyStoryReaction(
        story: InteractionTarget,
        emoji: String,
        timestamp: Int64,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let conversationID = try directConversation(db, creatingFor: source.aci)
        let id = try insertStoryReaction(
            db, conversationID: conversationID, story: story, emoji: emoji, timestamp: timestamp,
            direction: .incoming, senderAci: source.aci, guid: source.guid, senderDeviceId: source.deviceId
        )
        return .storedStoryReaction(messageID: id, conversationID: conversationID)
    }

    // swiftlint:disable:next function_parameter_count
    private static func insertStoryReaction(
        _ db: Database,
        conversationID: String,
        story: InteractionTarget,
        emoji: String,
        timestamp: Int64,
        direction: MessageDirection,
        senderAci: String?,
        guid: String?,
        senderDeviceId: Int?
    ) throws -> String {
        let id = UUID().uuidString.lowercased()
        // The row disappears like the reply beside it, under the chat's timer. A system row is never marked read
        // (`unreadIncoming` lists texts only), so both directions count from the reaction's own timestamp.
        let timer = try timerSeconds(db, conversationID)
        let expiresAt = ExpiryRule.outgoingExpiry(sentAt: date(timestamp), timerSeconds: timer).map(milliseconds)
        try insert(
            db,
            NewMessage(
                id: id, conversationID: conversationID, timestamp: timestamp, body: emoji, kind: .system,
                senderAci: senderAci, direction: direction, guid: guid, systemType: .storyReaction,
                expireTimerSeconds: timer, expiresAt: expiresAt
            ),
            senderDeviceId: senderDeviceId,
            conversationTimer: timer
        )
        try setStory(db, messageID: id, story)
        return id
    }

    /// Writes `story`'s identity and what the screen shows of it onto row `messageID`, resolved from the stored story
    /// now: its excerpt (nil when this device holds no such story) and its expiry (the stored one, else its timestamp
    /// + `StoryRules.lifetimeMilliseconds`).
    static func setStory(_ db: Database, messageID: String, _ story: InteractionTarget) throws {
        let aci = story.authorAci.lowercased()
        let stored = try Row.fetchOne(
            db,
            sql: "SELECT body, attachmentJSON, expiresAt FROM stories WHERE authorAci = ? AND timestamp = ?",
            arguments: [aci, story.timestamp]
        )
        // Named apart from the static `excerpt(body:attachmentJSON:)`: Xcode 26.6's Swift (hosted CI) cannot resolve a
        // local that shadows the function its own initializer calls.
        let storyExcerpt = stored.flatMap { row in
            Self.excerpt(body: row["body"], attachmentJSON: row["attachmentJSON"])
        }
        let fallback = story.timestamp.addingReportingOverflow(StoryRules.lifetimeMilliseconds)
        let expiresAt: Int64 = stored?["expiresAt"] ?? (fallback.overflow ? Int64.max : fallback.partialValue)
        let (kind, text): (String?, String?) = switch storyExcerpt {
        case let .text(line): ("text", line)
        case .photo: ("photo", nil)
        case .video: ("video", nil)
        case nil: (nil, nil)
        }
        try db.execute(
            sql: """
            UPDATE messages SET story_author_aci = ?, story_timestamp = ?, story_kind = ?, story_excerpt = ?,
                story_expires_at = ?
            WHERE id = ?
            """,
            arguments: [aci, story.timestamp, kind, text, expiresAt, messageID]
        )
    }

    /// A text story's first non-blank line, or Photo / Video by the pointer's content type.
    static func excerpt(body: String?, attachmentJSON: String?) -> StoryExcerpt? {
        if let body {
            let line = body.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
            return .text(line ?? "")
        }
        guard let pointer = attachmentJSON,
              let object = try? JSONSerialization.jsonObject(with: Data(pointer.utf8)) as? [String: Any]
        else { return nil }
        let type = (object["contentType"] as? String)?.lowercased() ?? ""
        return type.hasPrefix("video/") ? .video : .photo
    }

    /// The `StoryReplyPreview` of a snapshot row carrying `story_*` columns, nil on a row that names no story.
    static func storyPreview(_ row: Row) throws -> StoryReplyPreview? {
        guard let expiresAt: Int64 = row["story_expires_at"] else { return nil }
        let kind: String? = row["story_kind"]
        let excerpt: StoryExcerpt? = switch kind {
        case nil: nil
        case "text": .text(row["story_excerpt"] ?? "")
        case "photo": .photo
        case "video": .video
        default: throw MsgrStorageError.corruptRecord
        }
        return StoryReplyPreview(excerpt: excerpt, expiresAt: expiresAt)
    }
}
