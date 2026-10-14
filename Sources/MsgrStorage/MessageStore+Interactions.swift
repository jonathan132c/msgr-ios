import Foundation
import GRDB

/// One reaction write: the emoji, whether it is taken back, and when (ms-epoch).
struct ReactionChange {
    let emoji: String
    let remove: Bool
    let timestamp: Int64
}

/// Reactions, edits and pins (MSGR-5.7-IOS): the receive-side apply (inside `MessageStore.apply`'s one transaction)
/// and this device's own writes, which share the same SQL.
///
/// Invariants:
/// - A reaction or pin names its message by (target timestamp, target author): the sender's own message when the
///   author is the sender, else this device's outgoing message with that timestamp (a 1:1 chat has no third author).
///   One that names no message here is recorded as processed and otherwise `.ignored`.
/// - One reaction per (message, sender): a new emoji replaces the old one, `remove` deletes it.
/// - An edit is accepted ONLY from the original message's sender and only when its own timestamp is at most
///   `editWindow` (24 h) after the original's; the old body goes into `message_edits`, `edited_at` is set. Anything
///   else is recorded as a Dropped content system row and changes nothing.
/// - At most `maxPins` pins per conversation: a pin beyond that releases the oldest pin(s).
public extension MessageStore {
    /// How long after a message its sender may still edit it: 24 h, in ms.
    static let editWindow: Int64 = 24 * 60 * 60 * 1000
    /// How many messages one conversation keeps pinned.
    static let maxPins = 3

    // MARK: - This device's own writes

    /// Sets (or, with `remove`, clears) this device's reaction to `messageID`. `localAci` is this account's aci, the
    /// reaction's sender.
    func recordOwnReaction(
        messageID: String,
        emoji: String,
        remove: Bool,
        localAci: String,
        at timestamp: Int64
    ) throws(MsgrStorageError) {
        try write { db in
            guard try Self.messageExists(db, messageID) else { throw MsgrStorageError.messageNotFound }
            try Self.setReaction(
                db,
                messageID: messageID,
                sender: localAci.lowercased(),
                change: ReactionChange(emoji: emoji, remove: remove, timestamp: timestamp)
            )
        }
    }

    /// Replaces the body of this device's own text `messageID` with `body` and returns the message's timestamp (the
    /// edit's target). Throws `.editNotAllowed` for anything but an outgoing text within `editWindow` of `timestamp`.
    @discardableResult
    func recordOwnEdit(messageID: String, body: String, at timestamp: Int64) throws(MsgrStorageError) -> Int64 {
        try write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT timestamp, direction, kind FROM messages WHERE id = ?",
                arguments: [messageID]
            ) else { throw MsgrStorageError.messageNotFound }
            let original: Int64 = row["timestamp"]
            let direction: String = row["direction"]
            let kind: String = row["kind"]
            guard direction == MessageDirection.outgoing.rawValue, kind == MessageKind.text.rawValue,
                  Self.isWithinEditWindow(original: original, edit: timestamp)
            else { throw MsgrStorageError.editNotAllowed }
            try Self.replaceBody(db, messageID: messageID, body: body, at: timestamp)
            return original
        }
    }

    /// Pins (or, with `unpin`, unpins) `messageID` in its conversation, keeping at most `maxPins`.
    func recordOwnPin(messageID: String, unpin: Bool, at timestamp: Int64) throws(MsgrStorageError) {
        try write { db in
            guard let conversationID = try String.fetchOne(
                db,
                sql: "SELECT conversation_id FROM messages WHERE id = ?",
                arguments: [messageID]
            ) else { throw MsgrStorageError.messageNotFound }
            try Self.setPin(db, conversationID: conversationID, messageID: messageID, unpin: unpin, at: timestamp)
        }
    }

    /// Delete for me: removes `messageID` (and, by cascade, its reactions, edits and pin) from this device only.
    func deleteForMe(messageID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [messageID])
            guard db.changesCount == 1 else { throw MsgrStorageError.messageNotFound }
        }
    }

    /// The bodies `messageID` had before its edits, oldest first (the Edited history).
    func editHistory(messageID: String) throws(MsgrStorageError) -> [String] {
        try read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT COALESCE(old_body, '') FROM message_edits WHERE message_id = ? ORDER BY edited_at, id
                """,
                arguments: [messageID]
            )
        }
    }

    // MARK: - Receiving

    /// A reaction from the envelope's sender.
    internal static func applyReaction(
        target: InteractionTarget,
        change: ReactionChange,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let conversationID = try directConversation(db, of: source.aci),
              let messageID = try targetMessage(db, conversationID: conversationID, target: target, sender: source.aci)
        else { return .ignored }
        try setReaction(db, messageID: messageID, sender: source.aci, change: change)
        return .reactionApplied(messageID: messageID)
    }

    /// An edit from the envelope's sender: accepted only for the sender's own text within `editWindow`, else a
    /// Dropped content system row.
    internal static func applyEdit(
        targetTimestamp: Int64,
        body: String,
        timestamp: Int64,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let conversationID = try directConversation(db, of: source.aci)
        let messageID = try conversationID.flatMap { conversation in
            try ownTextOfSender(db, conversationID: conversation, timestamp: targetTimestamp, sender: source.aci)
        }
        guard isWithinEditWindow(original: targetTimestamp, edit: timestamp), let messageID else {
            let id = try insertSystemRow(.droppedContent, timestamp: timestamp, from: source, db: db)
            return .storedDroppedContent(messageID: id)
        }
        try replaceBody(db, messageID: messageID, body: body, at: timestamp)
        return .editApplied(messageID: messageID)
    }

    /// A pin or unpin from the envelope's sender.
    internal static func applyPin(
        target: InteractionTarget,
        unpin: Bool,
        timestamp: Int64,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let conversationID = try directConversation(db, of: source.aci),
              let messageID = try targetMessage(db, conversationID: conversationID, target: target, sender: source.aci)
        else { return .ignored }
        try setPin(db, conversationID: conversationID, messageID: messageID, unpin: unpin, at: timestamp)
        return .pinApplied(messageID: messageID)
    }

    // MARK: - SQL

    internal static func isWithinEditWindow(original: Int64, edit: Int64) -> Bool {
        edit >= original && edit - original <= editWindow
    }

    /// The text `target` names in `conversationID`: the sender's own incoming text when the target author is
    /// `sender`, else this device's outgoing text with that timestamp.
    private static func targetMessage(
        _ db: Database,
        conversationID: String,
        target: InteractionTarget,
        sender: String
    ) throws -> String? {
        let fromSender = target.authorAci.lowercased() == sender
        return try String.fetchOne(
            db,
            sql: """
            SELECT id FROM messages
            WHERE conversation_id = ? AND timestamp = ? AND kind = 'text' AND direction = ?
            ORDER BY rowid LIMIT 1
            """,
            arguments: [
                conversationID,
                target.timestamp,
                (fromSender ? MessageDirection.incoming : MessageDirection.outgoing).rawValue,
            ]
        )
    }

    /// The incoming text `sender` sent at `timestamp` in `conversationID` (what an edit may replace), or nil.
    private static func ownTextOfSender(
        _ db: Database,
        conversationID: String,
        timestamp: Int64,
        sender: String
    ) throws -> String? {
        try String.fetchOne(
            db,
            sql: """
            SELECT m.id FROM messages m JOIN conversations c ON c.id = m.conversation_id
            WHERE m.conversation_id = ? AND m.timestamp = ? AND m.kind = 'text' AND m.direction = 'incoming'
                AND COALESCE(m.sender_aci, c.recipient_aci) = ?
            ORDER BY m.rowid LIMIT 1
            """,
            arguments: [conversationID, timestamp, sender]
        )
    }

    private static func setReaction(
        _ db: Database,
        messageID: String,
        sender: String,
        change: ReactionChange
    ) throws {
        if change.remove {
            try db.execute(
                sql: "DELETE FROM reactions WHERE message_id = ? AND sender_aci = ?",
                arguments: [messageID, sender]
            )
            return
        }
        try db.execute(
            sql: """
            INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES (?, ?, ?, ?)
            ON CONFLICT (message_id, sender_aci) DO UPDATE SET emoji = excluded.emoji, reacted_at = excluded.reacted_at
            """,
            arguments: [messageID, sender, change.emoji, change.timestamp]
        )
    }

    /// Keeps the current body in `message_edits`, then replaces it and stamps `edited_at`.
    private static func replaceBody(_ db: Database, messageID: String, body: String, at timestamp: Int64) throws {
        try db.execute(
            sql: """
            INSERT INTO message_edits (message_id, old_body, edited_at) SELECT id, body, ? FROM messages WHERE id = ?
            """,
            arguments: [timestamp, messageID]
        )
        try db.execute(
            sql: "UPDATE messages SET body = ?, edited_at = ? WHERE id = ?",
            arguments: [body, timestamp, messageID]
        )
    }

    /// Pins (keeping only the `maxPins` most recent) or unpins `messageID`.
    private static func setPin(
        _ db: Database,
        conversationID: String,
        messageID: String,
        unpin: Bool,
        at timestamp: Int64
    ) throws {
        if unpin {
            try db.execute(sql: "DELETE FROM pins WHERE message_id = ?", arguments: [messageID])
            return
        }
        try db.execute(
            sql: """
            INSERT INTO pins (message_id, conversation_id, pinned_at) VALUES (?, ?, ?)
            ON CONFLICT (message_id) DO UPDATE SET pinned_at = excluded.pinned_at
            """,
            arguments: [messageID, conversationID, timestamp]
        )
        try db.execute(
            sql: """
            DELETE FROM pins WHERE conversation_id = ? AND message_id NOT IN (
                SELECT message_id FROM pins WHERE conversation_id = ? ORDER BY pinned_at DESC, rowid DESC LIMIT ?
            )
            """,
            arguments: [conversationID, conversationID, maxPins]
        )
    }

    private static func messageExists(_ db: Database, _ id: String) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ?)", arguments: [id]) ?? false
    }

    // MARK: - Snapshot

    /// Every reaction in `conversationID`, grouped per message and emoji: most reacted first, then the earliest.
    /// `includesMine` is true when a reaction's sender is not the conversation's peer (this account).
    internal static func fetchReactions(
        _ db: Database,
        _ conversationID: String
    ) throws -> [String: [MessageReaction]] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT r.message_id, r.emoji, count(*) AS n, MAX(r.sender_aci IS NOT c.recipient_aci) AS mine,
                MIN(r.reacted_at) AS first
            FROM reactions r
                JOIN messages m ON m.id = r.message_id
                JOIN conversations c ON c.id = m.conversation_id
            WHERE m.conversation_id = ?
            GROUP BY r.message_id, r.emoji
            ORDER BY n DESC, first, r.emoji
            """,
            arguments: [conversationID]
        )
        var grouped: [String: [MessageReaction]] = [:]
        for row in rows {
            let messageID: String = row["message_id"]
            grouped[messageID, default: []].append(
                MessageReaction(emoji: row["emoji"], count: row["n"], includesMine: row["mine"])
            )
        }
        return grouped
    }

    /// The conversation's pinned message ids, most recently pinned first.
    internal static func fetchPinnedIDs(_ db: Database, _ conversationID: String) throws -> [String] {
        try String.fetchAll(
            db,
            sql: "SELECT message_id FROM pins WHERE conversation_id = ? ORDER BY pinned_at DESC, rowid DESC",
            arguments: [conversationID]
        )
    }
}
