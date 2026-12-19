import Foundation
import GRDB

/// MSGR-19.5-IOS: one peer reaction a notification owes this account — a reaction SET (never removed) by the peer of a
/// direct chat on a message this account authored. It names the reaction by the target's random local message id, the
/// reactor's aci and the reactor's own reaction timestamp, so a replaced emoji (a new timestamp) is a new notice and
/// the same reaction delivered twice is one. Built only by `MessageStore.applyReaction`, inside the envelope's
/// transaction; the aci never leaves the shell's delivery code (no screen or notification receives it).
public struct ReactionNotice: Equatable, Hashable, Sendable {
    /// The reacted message: an OUTGOING row of this account.
    public let messageID: String
    public let reactorAci: String
    public let reactedAt: Int64

    public init(messageID: String, reactorAci: String, reactedAt: Int64) {
        self.messageID = messageID
        self.reactorAci = reactorAci
        self.reactedAt = reactedAt
    }
}

/// What the reacted message is: a message with a `role = 'file'` image attachment is a photo, any other
/// `role = 'file'` attachment (a voice message included) a file, and a text — link-preview thumbnails
/// (`role = 'linkPreview'`) ignored — a comment. MSGR-5.26-IOS: it no longer feeds the notification's copy (the
/// reaction's emoji does); the read model still carries it.
public enum ReactionTargetKind: String, Equatable, Sendable {
    case comment
    case photo
    case file
}

/// The display-only facts a reaction notification is composed from, read after the reaction was decrypted and
/// committed — never from the push. Carries no aci.
public struct ReactionNotification: Equatable, Sendable {
    public let notice: ReactionNotice
    /// The reacted message's (direct) conversation, which a tap or the in-app banner opens.
    public let conversationID: String
    /// The conversation's stored title: the reactor's display name (`DisplayNameRule`), nil when untitled.
    public let title: String?
    public let avatar: Data?
    /// MSGR-5.26-IOS: the reaction's stored emoji, exactly as `ReactionEmoji` validated it and `reactions.emoji` keeps
    /// it; it alone picks the notification's copy (liked / disliked / loves / reacted to).
    public let emoji: String
    public let kind: ReactionTargetKind
    public let isMuted: Bool
    /// True once a surface announced it (or nothing is owed any more): the app's banner / local notification and the
    /// Notification Service Extension's rewrite each check it, so one reaction never notifies twice.
    public let alreadyNotified: Bool
    /// MSGR-11.277-IOS: the reactor's stored "allows screenshots" flag (this read is direct-conversation only); the
    /// in-app banner's avatar draws the warning dot from it.
    public let peerScreenshotsAllowed: Bool

    public init(
        notice: ReactionNotice, conversationID: String, title: String?, avatar: Data? = nil,
        emoji: String, kind: ReactionTargetKind, isMuted: Bool = false, alreadyNotified: Bool = false,
        peerScreenshotsAllowed: Bool = false
    ) {
        self.peerScreenshotsAllowed = peerScreenshotsAllowed
        self.notice = notice
        self.conversationID = conversationID
        self.title = title
        self.avatar = avatar
        self.emoji = emoji
        self.kind = kind
        self.isMuted = isMuted
        self.alreadyNotified = alreadyNotified
    }
}

/// MSGR-19.5-IOS: the owed-announcement records (`v25_reaction_notifications`) and the read model of a reaction
/// notification, shared by the app (DeliveryModel+Reactions.swift) and the Notification Service Extension
/// (ExtensionDelivery+Reactions.swift) — whichever process stored the reaction, the other can still announce it.
///
/// Invariants:
/// - An owed record is written ONLY in the reaction's apply transaction, stamped with this device's receipt time
///   (`received_at`, never the sender's claim), and cascades away with its message.
/// - A notice resolves to content only while the very reaction it names is still stored (not removed or replaced),
///   its target is this account's outgoing message in an unblocked direct conversation and the reactor is that chat's
///   peer — so an own reaction (synced or local, sender = this account) can never resolve.
/// - Nothing here logs.
public extension MessageStore {
    /// The notification content `notice` resolves to, or nil when it no longer names a stored, notifiable reaction.
    func reactionNotification(for notice: ReactionNotice) throws(MsgrStorageError) -> ReactionNotification? {
        try read { db in try Self.reactionNotification(db, notice) }
    }

    /// Marks `notice` announced (by either process); a notice with no owed record stays not owed.
    func markReactionNotified(_ notice: ReactionNotice) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                UPDATE reaction_notifications SET notified = 1
                WHERE message_id = ? AND sender_aci = ? AND reacted_at = ?
                """,
                arguments: [notice.messageID, notice.reactorAci, notice.reactedAt]
            )
        }
    }

    /// The newest reaction still owed a notification whose envelope this device processed at or after
    /// `receivedSince` (ms-epoch, this device's clock): what an alert push's extension announces when the app's wake
    /// stored the reaction first. Nil when there is none.
    func newestOwedReaction(receivedSince: Int64) throws(MsgrStorageError) -> ReactionNotice? {
        try read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT o.message_id, o.sender_aci, o.reacted_at FROM reaction_notifications o
                \(Self.notifiableReactionJoin)
                WHERE o.notified = 0 AND o.received_at >= ?
                ORDER BY o.received_at DESC, o.rowid DESC
                LIMIT 1
                """,
                arguments: [receivedSince]
            ) else { return nil }
            return ReactionNotice(
                messageID: row["message_id"], reactorAci: row["sender_aci"], reactedAt: row["reacted_at"]
            )
        }
    }

    /// Deletes every owed record already announced or received before `receivedBefore` (ms-epoch): neither can be
    /// announced again. The app calls this in its launch open, beside `pruneExtensionNotified`.
    func pruneReactionNotifications(receivedBefore: Int64) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "DELETE FROM reaction_notifications WHERE notified = 1 OR received_at < ?",
                arguments: [receivedBefore]
            )
        }
    }
}

extension MessageStore {
    /// Joins an owed record (`o`) to the very reaction it names, its outgoing target and that target's unblocked
    /// direct conversation whose peer is the reactor.
    static let notifiableReactionJoin = """
    JOIN reactions r ON r.message_id = o.message_id AND r.sender_aci = o.sender_aci AND r.reacted_at = o.reacted_at
    JOIN messages m ON m.id = o.message_id
    JOIN conversations c ON c.id = m.conversation_id
        AND m.direction = 'outgoing' AND m.kind = 'text'
        AND c.kind = 'direct' AND c.recipient_aci = o.sender_aci AND c.blocked = 0
    """

    /// `applyReaction`'s outcome for the reaction it just stored on `messageID`: a reaction SET on this account's own
    /// (outgoing) message is owed a notification — recorded in this same transaction, the same reaction delivered again
    /// keeping its first record — and returned as the outcome's `notice`; a removal, or a reaction to the sender's own
    /// message, is not. Re-derived from the decision `targetMessage` made: the row is OUTGOING exactly when the
    /// target's author is not the sender.
    static func reactionApplied(
        _ db: Database,
        messageID: String,
        target: InteractionTarget,
        change: ReactionChange,
        from source: EnvelopeSource
    ) throws -> IncomingApplyOutcome {
        guard !change.remove, target.authorAci.lowercased() != source.aci else {
            return .reactionApplied(messageID: messageID)
        }
        let notice = ReactionNotice(messageID: messageID, reactorAci: source.aci, reactedAt: change.timestamp)
        try db.execute(
            sql: """
            INSERT OR IGNORE INTO reaction_notifications (message_id, sender_aci, reacted_at, received_at)
            VALUES (?, ?, ?, ?)
            """,
            arguments: [notice.messageID, notice.reactorAci, notice.reactedAt, source.receivedAt]
        )
        return .reactionApplied(messageID: messageID, notice: notice)
    }

    static func reactionNotification(_ db: Database, _ notice: ReactionNotice) throws -> ReactionNotification? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT c.id, c.title, c.muted, r.emoji,
                (SELECT p.avatar FROM peer_profiles p WHERE p.aci = c.recipient_aci) AS avatar,
                (SELECT p.screenshots_allowed FROM peer_profiles p
                 WHERE p.aci = c.recipient_aci) AS screenshots_allowed,
                EXISTS (
                    SELECT 1 FROM attachments a
                    WHERE a.message_id = m.id AND a.role = 'file' AND a.content_type LIKE 'image/%'
                ) AS photo,
                EXISTS (SELECT 1 FROM attachments a WHERE a.message_id = m.id AND a.role = 'file') AS file,
                COALESCE((
                    SELECT n.notified FROM reaction_notifications n
                    WHERE n.message_id = r.message_id AND n.sender_aci = r.sender_aci
                        AND n.reacted_at = r.reacted_at
                ), 1) AS notified
            FROM reactions r
            JOIN messages m ON m.id = r.message_id
            JOIN conversations c ON c.id = m.conversation_id
            WHERE r.message_id = ? AND r.sender_aci = ? AND r.reacted_at = ?
                AND m.direction = 'outgoing' AND m.kind = 'text'
                AND c.kind = 'direct' AND c.recipient_aci = r.sender_aci AND c.blocked = 0
                AND NOT \(screenshotLockedSQL)
            """,
            arguments: [notice.messageID, notice.reactorAci, notice.reactedAt]
        ) else { return nil }
        let photo: Bool = row["photo"]
        let file: Bool = row["file"]
        return ReactionNotification(
            notice: notice,
            conversationID: row["id"],
            title: row["title"],
            avatar: row["avatar"],
            emoji: row["emoji"],
            kind: photo ? .photo : (file ? .file : .comment),
            isMuted: row["muted"],
            alreadyNotified: row["notified"],
            peerScreenshotsAllowed: row["screenshots_allowed"] as Bool? ?? false
        )
    }
}
