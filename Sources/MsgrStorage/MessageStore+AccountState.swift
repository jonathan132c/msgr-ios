import Foundation
import GRDB
import MsgrCore

/// The apply half of the linked-device account-state sync (MSGR-7.5-IOS, docs/linked-account-state.md): every
/// `AccountStateEvent` is written inside `MessageStore.apply`'s ONE transaction, with the envelope's
/// `processed_envelopes` row, so a change and its guid commit together or not at all.
///
/// Invariants:
/// - Only ever reached for an own-account, own-identity `sync` envelope (`EnvelopeProcessor`); `source.aci` is this
///   account's own aci.
/// - Last-writer-wins per state key (`AccountStateVersions`): a change older than the stored one, or equal to it, is
///   only recorded (`.ignored`), so a duplicate, a replay under a new guid or an out-of-order delivery is a no-op.
/// - Nothing is invented: a change naming a message, or a 1:1 chat, this device does not hold is only recorded. The one
///   exception is a block, which mirrors the server's block list (the change is sent only after its 2xx) exactly as
///   the launch reconcile does: a blocked peer without a chat gets a hidden, blocked request.
/// - Nothing here logs; no change carries or writes a key or a credential.
extension MessageStore {
    /// `apply`'s account-state kinds. `files` removes the attachment files of messages a `delete` removed, and of a
    /// card an edit invalidated.
    static func applyAccountState(
        _ event: AccountStateEvent,
        from source: EnvelopeSource,
        db: Database,
        files: any AttachmentFileRemoving
    ) throws -> IncomingApplyOutcome {
        let own = source.aci
        let applied: Bool
        switch event {
        case let .reaction(peer, target, emoji, remove, timestamp):
            applied = try applyOwnReaction(
                peer: peer, target: target, change: ReactionChange(emoji: emoji, remove: remove, timestamp: timestamp),
                own: own, db: db
            )
        case let .edit(peer, targetTimestamp, body, timestamp):
            guard let messageID = try applyOwnEdit(
                peer: peer, targetTimestamp: targetTimestamp, body: body, timestamp: timestamp, db: db
            ) else { return .ignored }
            try invalidateLinkPreview(db, messageID: messageID, body: body, files: files)
            return .editApplied(messageID: messageID)
        case let .pin(peer, target, unpin, timestamp):
            applied = try applyOwnPin(
                peer: peer, target: target, change: (unpin: unpin, timestamp: timestamp), own: own, db: db
            )
        case let .timer(peer, seconds, timestamp):
            applied = try applyOwnTimer(peer: peer, seconds: seconds, timestamp: timestamp, source: source, db: db)
        case let .messageState(author, timestamps, read, timestamp):
            applied = try applyMessageState(
                author: normalized(author), timestamps: timestamps, read: (read, at: timestamp), own: own, db: db
            )
        case let .delete(target, _):
            applied = try applyAccountDelete(target: target, own: own, db: db, files: files)
        case .block, .folders, .privacy, .nickname:
            applied = try applyAccountWide(event, db: db)
        }
        return applied ? .accountStateApplied : .ignored
    }

    /// The account-wide kinds that name no message: block, folders, privacy and (MSGR-18.5-IOS) a contact nickname —
    /// strictly newer per peer, never queued, so an applied nickname is never echoed.
    private static func applyAccountWide(_ event: AccountStateEvent, db: Database) throws -> Bool {
        switch event {
        case let .block(peer, blocked, timestamp):
            try applyBlock(peer: peer, blocked: blocked, timestamp: timestamp, db: db)
        case let .folders(folders, timestamp):
            try applyFolders(folders, timestamp: timestamp, db: db)
        case let .privacy(privacy, timestamp):
            try applyPrivacy(privacy, timestamp: timestamp, db: db)
        case let .nickname(peer, nickname, timestamp):
            try normalizedAci(peer).map { aci in
                try PeerProfileStore.applySyncedNickname(db, aci: aci, nickname: nickname, timestamp: timestamp)
            } ?? false
        default:
            false
        }
    }

    /// `aci` lowercased when it is a UUID, else nil.
    private static func normalizedAci(_ aci: String) -> String? {
        UUID(uuidString: aci).map { $0.uuidString.lowercased() }
    }

    // MARK: - Messages

    private static func applyOwnReaction(
        peer: String,
        target: InteractionTarget,
        change: ReactionChange,
        own: String,
        db: Database
    ) throws -> Bool {
        guard change.remove || ReactionEmoji.isValid(change.emoji),
              let messageID = try ownTarget(db, peer: peer, target: target, own: own),
              try AccountStateVersions.accept(
                  db,
                  key: AccountStateVersions.reactionKey(messageID: messageID),
                  timestamp: change.timestamp,
                  value: change.remove ? "" : change.emoji
              )
        else { return false }
        try setReaction(db, messageID: messageID, sender: own, change: change)
        return true
    }

    /// An own edit: only of this account's own text in the chat with `peer`, within `editWindow` of it (by the
    /// account's own timestamps — no arrival check: the sender is this account), and only when newer than the
    /// message's last edit. Returns the edited message's id, nil when nothing changed.
    private static func applyOwnEdit(
        peer: String,
        targetTimestamp: Int64,
        body: String,
        timestamp: Int64,
        db: Database
    ) throws -> String? {
        guard isWithinEditWindow(original: targetTimestamp, edit: timestamp),
              let conversationID = try directConversation(db, of: normalized(peer)),
              let row = try Row.fetchOne(
                  db,
                  sql: """
                  SELECT id, edited_at FROM messages
                  WHERE conversation_id = ? AND timestamp = ? AND kind = 'text' AND direction = 'outgoing'
                  ORDER BY rowid LIMIT 1
                  """,
                  arguments: [conversationID, targetTimestamp]
              )
        else { return nil }
        let editedAt: Int64? = row["edited_at"]
        if let editedAt, timestamp <= editedAt {
            return nil
        }
        let messageID: String = row["id"]
        try replaceBody(db, messageID: messageID, body: body, at: timestamp)
        return messageID
    }

    private static func applyOwnPin(
        peer: String,
        target: InteractionTarget,
        change: (unpin: Bool, timestamp: Int64),
        own: String,
        db: Database
    ) throws -> Bool {
        let (unpin, timestamp) = change
        guard let messageID = try ownTarget(db, peer: peer, target: target, own: own),
              let conversationID = try String.fetchOne(
                  db,
                  sql: "SELECT conversation_id FROM messages WHERE id = ?",
                  arguments: [messageID]
              ),
              try AccountStateVersions.accept(
                  db,
                  key: AccountStateVersions.pinKey(messageID: messageID),
                  timestamp: timestamp,
                  value: unpin ? "0" : "1"
              )
        else { return false }
        try setPin(db, conversationID: conversationID, messageID: messageID, unpin: unpin, at: timestamp)
        return true
    }

    /// An explicit timer change (0 = stop) on an existing 1:1 chat, with the outgoing "You set disappearing messages
    /// to …" row a local change writes — tied to the envelope's guid.
    private static func applyOwnTimer(
        peer: String,
        seconds: Int,
        timestamp: Int64,
        source: EnvelopeSource,
        db: Database
    ) throws -> Bool {
        let value = DisappearingTimer.normalized(seconds)
        guard let conversationID = try directConversation(db, of: normalized(peer)),
              try AccountStateVersions.accept(
                  db,
                  key: AccountStateVersions.timerKey(conversationID: conversationID),
                  timestamp: timestamp,
                  value: String(value)
              )
        else { return false }
        try storeTimer(db, conversationID: conversationID, seconds: value)
        try insert(
            db,
            NewMessage(
                id: UUID().uuidString.lowercased(),
                conversationID: conversationID,
                timestamp: timestamp,
                body: DisappearingTimer.localChangeText(seconds: value),
                kind: .system,
                direction: .outgoing,
                status: .sent,
                guid: source.guid
            ),
            senderDeviceId: source.deviceId
        )
        return true
    }

    /// Delivered / read by another own device: the named incoming rows move forward only (NULL < delivered < read);
    /// a read starts each disappearing countdown at its time and recounts the chat's unread messages.
    private static func applyMessageState(
        author: String,
        timestamps: [Int64],
        read: (Bool, at: Int64),
        own: String,
        db: Database
    ) throws -> Bool {
        guard !timestamps.isEmpty, author != own else { return false }
        let rows = try incomingRows(db, author: author, timestamps: timestamps)
        guard !rows.isEmpty else { return false }
        return try read.0 ? markSyncedRead(db, rows: rows, at: read.at) : markSyncedDelivered(db, rows: rows)
    }

    /// The incoming texts `author` (lowercased) sent at `timestamps`, in any conversation, with their conversation.
    private static func incomingRows(
        _ db: Database,
        author: String,
        timestamps: [Int64]
    ) throws -> [(id: String, conversationID: String)] {
        var arguments: StatementArguments = [author]
        arguments += StatementArguments(timestamps)
        return try Row.fetchAll(
            db,
            sql: """
            SELECT m.id, m.conversation_id FROM messages m JOIN conversations c ON c.id = m.conversation_id
            WHERE m.direction = 'incoming' AND m.kind = 'text' AND COALESCE(m.sender_aci, c.recipient_aci) = ?
                AND m.timestamp IN (\(placeholders(timestamps.count)))
            """,
            arguments: arguments
        ).map { row in (row["id"], row["conversation_id"]) }
    }

    /// Delivered by another own device: rows not yet acknowledged become `delivered` (forward only).
    private static func markSyncedDelivered(
        _ db: Database,
        rows: [(id: String, conversationID: String)]
    ) throws -> Bool {
        try db.execute(
            sql: """
            UPDATE messages SET status = 'delivered' WHERE status IS NULL AND id IN (\(placeholders(rows.count)))
            """,
            arguments: StatementArguments(rows.map(\.id))
        )
        return db.changesCount > 0
    }

    /// Read by another own device at `timestamp`: the rows become `read` (each disappearing countdown starts then)
    /// and each touched chat's unread count is recounted.
    private static func markSyncedRead(
        _ db: Database,
        rows: [(id: String, conversationID: String)],
        at timestamp: Int64
    ) throws -> Bool {
        var byConversation: [String: [String]] = [:]
        for row in rows {
            byConversation[row.conversationID, default: []].append(row.id)
        }
        var changed = 0
        for (conversationID, messageIDs) in byConversation.sorted(by: { $0.key < $1.key }) {
            try startCountdowns(db, conversationID: conversationID, messageIDs: messageIDs, readAt: timestamp)
            try db.execute(
                sql: """
                UPDATE messages SET status = 'read'
                WHERE status IS NOT 'read' AND id IN (\(placeholders(messageIDs.count)))
                """,
                arguments: StatementArguments(messageIDs)
            )
            changed += db.changesCount
            try db.execute(
                sql: """
                UPDATE conversations SET unread_count = (
                    SELECT count(*) FROM messages
                    WHERE conversation_id = conversations.id AND direction = 'incoming' AND kind = 'text'
                        AND status IS NOT 'read'
                ) WHERE id = ?
                """,
                arguments: [conversationID]
            )
        }
        return changed > 0
    }

    /// An account-scoped deletion: the message `target` names — this account's own row when the author is this
    /// account, else the author's incoming row — goes with its reactions, edits, pin and attachment rows (cascade);
    /// its stored files are removed through `files`, and its `reaction:` / `pin:` versions are pruned. None held here:
    /// only recorded.
    ///
    /// MSGR-11.73-IOS: the wire names an own message by timestamp alone (no conversation), so an own target applies
    /// only when exactly ONE outgoing text holds that timestamp. Two or more (the same millisecond in different chats)
    /// cannot be told apart: deleting all of them would remove messages the account never deleted, so nothing is
    /// deleted and the change is only recorded — the contract's rule for a target this device cannot resolve.
    private static func applyAccountDelete(
        target: InteractionTarget,
        own: String,
        db: Database,
        files: any AttachmentFileRemoving
    ) throws -> Bool {
        let author = normalized(target.authorAci)
        let ids: [String] = if author == own {
            try String.fetchAll(
                db,
                sql: """
                SELECT id FROM messages WHERE direction = 'outgoing' AND kind = 'text' AND timestamp = ? LIMIT 2
                """,
                arguments: [target.timestamp]
            )
        } else {
            try String.fetchAll(
                db,
                sql: """
                SELECT m.id FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.direction = 'incoming' AND m.kind = 'text' AND m.timestamp = ?
                    AND COALESCE(m.sender_aci, c.recipient_aci) = ?
                """,
                arguments: [target.timestamp, author]
            )
        }
        guard !ids.isEmpty, author != own || ids.count == 1 else { return false }
        let stored = try localFiles(of: ids, db: db)
        try AccountStateVersions.prune(db, messageIDs: ids)
        try db.execute(
            sql: "DELETE FROM messages WHERE id IN (\(placeholders(ids.count)))",
            arguments: StatementArguments(ids)
        )
        for entry in stored {
            files.removeAttachmentFiles(messageID: entry.messageID, fileIDs: entry.fileIDs)
        }
        return true
    }

    // MARK: - Helpers

    /// The text `target` names in the 1:1 chat with `peer`: this account's own outgoing text when the target's author
    /// is `own`, the peer's incoming one when it is the peer, nil otherwise or when no such row is held.
    private static func ownTarget(
        _ db: Database,
        peer: String,
        target: InteractionTarget,
        own: String
    ) throws -> String? {
        let peer = normalized(peer)
        let author = normalized(target.authorAci)
        guard author == own || author == peer,
              let conversationID = try directConversation(db, of: peer)
        else { return nil }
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
                (author == own ? MessageDirection.outgoing : MessageDirection.incoming).rawValue,
            ]
        )
    }

    /// `aci` as stored: a UUID lowercased; anything else unchanged (so it matches nothing).
    static func normalized(_ aci: String) -> String {
        UUID(uuidString: aci).map { $0.uuidString.lowercased() } ?? aci
    }
}
