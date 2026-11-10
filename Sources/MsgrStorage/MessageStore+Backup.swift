import Foundation
import GRDB

/// One conversation as the secure-backup archive reads it (MSGR-9.4-IOS). `kind` is the archive's spelling
/// (`direct` / `group` / `self`); `title` is "" for an untitled conversation; `timerSeconds` is 0 when the timer is
/// Off.
public struct BackupConversationRow: Equatable, Sendable {
    public let id: String
    public let kind: String
    public let peerAci: String?
    public let groupId: String?
    public let title: String
    public let pinned: Bool
    public let timerSeconds: Int
}

/// The quote of an archived message: the quoted message's timestamp and author, and its text — "" when the quoted
/// message is not itself archived (excluded, deleted or expired), so a quote never carries an excluded message's text.
public struct BackupQuoteRow: Equatable, Sendable {
    public let timestamp: Int64
    public let authorAci: String
    public let text: String
}

/// One attachment pointer as the content document carries it: only for a file whose row still holds the full pointer
/// material (object id, transport key and base nonce) — once a received file is stored that key is dropped
/// (MSGR-5.5-IOS), so such a file cannot be restored from the relay and is not archived as a pointer.
public struct BackupAttachmentRow: Equatable, Sendable {
    public let attachmentId: String
    public let key: Data
    public let nonce: Data
    public let digest: Data
    public let size: Int64
    public let contentType: String
    public let fileName: String?
    public let durationMs: Int64?
    public let viewOnce: Bool
    public let width: Int?
    public let height: Int?
}

/// One archived message. `status` is the archive's spelling (`sending|sent|delivered|read`); `senderAci` is this
/// account's aci for a message this device sent.
public struct BackupMessageRow: Equatable, Sendable {
    public let messageID: String
    public let cursor: BackupMessageCursor
    public let conversationID: String
    public let senderAci: String
    public let timestamp: Int64
    public let body: String?
    public let quote: BackupQuoteRow?
    public let status: String
    public let expireTimerSeconds: Int?
    public let attachments: [BackupAttachmentRow]
}

/// Where the next page of a conversation's archived messages starts: after (timestamp, rowid).
public struct BackupMessageCursor: Equatable, Sendable {
    public let timestamp: Int64
    public let rowID: Int64
}

/// One reaction to an archived message, its target named by (timestamp, author) as the content document does.
public struct BackupReactionRow: Equatable, Sendable {
    public let conversationID: String
    public let targetTimestamp: Int64
    public let targetAuthorAci: String
    public let authorAci: String
    public let emoji: String
}

/// One pin of an archived message, in pin order (oldest first).
public struct BackupPinRow: Equatable, Sendable {
    public let conversationID: String
    public let targetTimestamp: Int64
    public let targetAuthorAci: String
}

/// The secure-backup archive's read adapters (MSGR-9.4-IOS, docs/secure-backups.md "Archive").
///
/// Invariants:
/// - Only conversations, eligible messages, their reactions and pins are readable here: no preference, session,
///   prekey, identity or key column is ever selected, so the archive cannot carry settings, sessions or prekeys.
/// - A message is eligible ONLY when it is a text row (never a system row), its insert-derived `exclude_from_backup`
///   is 0 (MSGR-5.3-IOS: a chat or message timer under one day), its own timer is not an active timer under one day
///   (timer 0 / NULL is Off and does not exclude), and none of its files is view-once.
/// - A quote whose original is not an eligible message of the same conversation reads with `text` "" (the
///   `deleteExpired` quote match): an excluded message's text never leaks through a reply.
/// - Messages are read a page at a time (`after` a cursor, at most `limit`), so a backup never holds the whole history.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public extension MessageStore {
    /// The archive's message eligibility over a row aliased `alias` (see the invariants above).
    internal static func backupEligibleSQL(_ alias: String) -> String {
        """
        \(alias).kind = 'text' AND \(alias).system_type IS NULL AND \(alias).exclude_from_backup = 0
            AND NOT (COALESCE(\(alias).expire_timer_seconds, 0) > 0 AND \(alias).expire_timer_seconds < 86400)
            AND NOT EXISTS (
                SELECT 1 FROM attachments v WHERE v.message_id = \(alias).id AND v.view_once = 1
            )
        """
    }

    /// The author of message row `alias` in conversation `conv`: the local aci (bound first) when outgoing.
    internal static func backupAuthorSQL(_ alias: String, conversation conv: String) -> String {
        "CASE \(alias).direction WHEN 'outgoing' THEN ? "
            + "ELSE COALESCE(\(alias).sender_aci, \(conv).recipient_aci) END"
    }

    /// Every conversation, in a stable order (id). Local-only titles go through the same ExportableTitle rule as
    /// the initial-state snapshot and history transfer, so a private nickname never enters a backup archive.
    func backupConversations() throws(MsgrStorageError) -> [BackupConversationRow] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT c.id, c.kind, c.recipient_aci, c.title, c.pinned, c.timer_seconds, g.id AS group_id,
                    \(ExportableTitle.peerColumns)
                FROM conversations c LEFT JOIN groups g ON g.conversation_id = c.id
                    \(ExportableTitle.peerJoin)
                ORDER BY c.id
                """
            ).map { row in
                let kind: String = row["kind"]
                let archiveKind: String
                switch kind {
                case ConversationKind.direct.rawValue: archiveKind = "direct"
                case ConversationKind.group.rawValue: archiveKind = "group"
                case ConversationKind.noteToSelf.rawValue: archiveKind = "self"
                default: throw MsgrStorageError.corruptRecord
                }
                let timer: Int? = row["timer_seconds"]
                return BackupConversationRow(
                    id: row["id"],
                    kind: archiveKind,
                    peerAci: archiveKind == "direct" ? row["recipient_aci"] : nil,
                    groupId: archiveKind == "group" ? row["group_id"] : nil,
                    title: ExportableTitle.resolve(row) ?? "",
                    pinned: row["pinned"],
                    timerSeconds: max(timer ?? 0, 0)
                )
            }
        }
    }

    /// Up to `limit` eligible messages of `conversationID` after `cursor` (from the start when nil), oldest first.
    /// `localAci` is this account's aci: the sender of an outgoing row and the author of a quote with none stored.
    func backupMessages(
        conversationID: String,
        localAci: String,
        after cursor: BackupMessageCursor?,
        limit: Int
    ) throws(MsgrStorageError) -> [BackupMessageRow] {
        let local = localAci.lowercased()
        return try read { db in
            var arguments: StatementArguments = [local, local, conversationID]
            var page = ""
            if let cursor {
                // A row-value bound, so SQLite seeks the (conversation_id, timestamp) index to the cursor instead of
                // walking every earlier entry of the conversation on each page.
                page = " AND (m.timestamp, m.rowid) > (?, ?)"
                arguments += [cursor.timestamp, cursor.rowID]
            }
            arguments += [max(limit, 1)]
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT m.rowid AS row_id, m.id, m.conversation_id, m.timestamp, m.body, m.status, m.direction,
                    m.expire_timer_seconds, m.quote_timestamp, m.quote_text,
                    \(Self.backupAuthorSQL("m", conversation: "c")) AS author,
                    COALESCE(m.quote_author_aci, ?) AS quote_author,
                    EXISTS (
                        SELECT 1 FROM messages d
                        WHERE d.conversation_id = m.conversation_id AND d.id != m.id
                            AND d.timestamp = m.quote_timestamp
                            AND CASE d.direction
                                WHEN 'incoming' THEN m.quote_author_aci = COALESCE(d.sender_aci, c.recipient_aci)
                                ELSE (m.quote_author_aci IS NULL OR m.quote_author_aci IS NOT c.recipient_aci)
                            END
                            AND \(Self.backupEligibleSQL("d"))
                    ) AS quote_archived
                FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.conversation_id = ? AND \(Self.backupEligibleSQL("m"))\(page)
                ORDER BY m.timestamp, m.rowid
                LIMIT ?
                """,
                arguments: arguments
            )
            let ids: [String] = rows.map { $0["id"] }
            let pointers = try Self.backupPointers(db, messageIDs: ids)
            return rows.compactMap { row in Self.backupMessage(row, pointers: pointers[row["id"]] ?? []) }
        }
    }

    /// The reactions to `messageIDs` (archived messages of one page), oldest first.
    func backupReactions(messageIDs: [String], localAci: String) throws(MsgrStorageError) -> [BackupReactionRow] {
        guard !messageIDs.isEmpty else { return [] }
        return try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT m.conversation_id, m.timestamp, r.sender_aci, r.emoji,
                    \(Self.backupAuthorSQL("m", conversation: "c")) AS author
                FROM reactions r
                JOIN messages m ON m.id = r.message_id
                JOIN conversations c ON c.id = m.conversation_id
                WHERE r.message_id IN (\(Self.placeholders(messageIDs.count)))
                ORDER BY m.timestamp, m.rowid, r.reacted_at, r.sender_aci
                """,
                arguments: StatementArguments([localAci.lowercased()] + messageIDs)
            ).compactMap { row in
                guard let author: String = row["author"] else { return nil }
                return BackupReactionRow(
                    conversationID: row["conversation_id"],
                    targetTimestamp: row["timestamp"],
                    targetAuthorAci: author,
                    authorAci: row["sender_aci"],
                    emoji: row["emoji"]
                )
            }
        }
    }

    /// The pins of `conversationID` whose message is archived, in pin order (oldest first).
    func backupPins(conversationID: String, localAci: String) throws(MsgrStorageError) -> [BackupPinRow] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT m.timestamp, \(Self.backupAuthorSQL("m", conversation: "c")) AS author
                FROM pins p
                JOIN messages m ON m.id = p.message_id
                JOIN conversations c ON c.id = m.conversation_id
                WHERE p.conversation_id = ? AND \(Self.backupEligibleSQL("m"))
                ORDER BY p.pinned_at, m.timestamp
                """,
                arguments: [localAci.lowercased(), conversationID]
            ).compactMap { row in
                guard let author: String = row["author"] else { return nil }
                return BackupPinRow(
                    conversationID: conversationID,
                    targetTimestamp: row["timestamp"],
                    targetAuthorAci: author
                )
            }
        }
    }
}

extension MessageStore {
    /// The pointer rows of `messageIDs`' ordinary files that still hold their full material, per message, in order.
    static func backupPointers(_ db: Database, messageIDs: [String]) throws -> [String: [BackupAttachmentRow]] {
        guard !messageIDs.isEmpty else { return [:] }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT message_id, remote_id, transport_key, transport_nonce, digest, size, content_type, file_name,
                duration_ms, view_once, width, height
            FROM attachments
            WHERE role = '\(fileRole)' AND message_id IN (\(placeholders(messageIDs.count)))
                AND remote_id IS NOT NULL AND transport_key IS NOT NULL AND transport_nonce IS NOT NULL
            ORDER BY message_id, position
            """,
            arguments: StatementArguments(messageIDs)
        )
        var byMessage: [String: [BackupAttachmentRow]] = [:]
        for row in rows {
            byMessage[row["message_id"], default: []].append(
                BackupAttachmentRow(
                    attachmentId: row["remote_id"],
                    key: row["transport_key"],
                    nonce: row["transport_nonce"],
                    digest: row["digest"],
                    size: row["size"],
                    contentType: row["content_type"],
                    fileName: row["file_name"],
                    durationMs: row["duration_ms"],
                    viewOnce: row["view_once"],
                    width: row["width"],
                    height: row["height"]
                )
            )
        }
        return byMessage
    }

    /// One message row as the archive reads it; nil when it has no author to name (it cannot be archived).
    static func backupMessage(_ row: Row, pointers: [BackupAttachmentRow]) -> BackupMessageRow? {
        guard let author: String = row["author"] else { return nil }
        let direction: String = row["direction"]
        let stored: String? = row["status"]
        let status = stored ?? (direction == MessageDirection.outgoing.rawValue ? "sending" : "delivered")
        var quote: BackupQuoteRow?
        if let quoteTimestamp: Int64 = row["quote_timestamp"], let quoteAuthor: String = row["quote_author"] {
            let archived: Bool = row["quote_archived"]
            quote = BackupQuoteRow(
                timestamp: quoteTimestamp,
                authorAci: quoteAuthor,
                text: archived ? (row["quote_text"] ?? "") : ""
            )
        }
        let timer: Int? = row["expire_timer_seconds"]
        return BackupMessageRow(
            messageID: row["id"],
            cursor: BackupMessageCursor(timestamp: row["timestamp"], rowID: row["row_id"]),
            conversationID: row["conversation_id"],
            senderAci: author,
            timestamp: row["timestamp"],
            body: row["body"],
            quote: quote,
            status: status,
            expireTimerSeconds: (timer ?? 0) > 0 ? timer : nil,
            attachments: pointers
        )
    }
}
