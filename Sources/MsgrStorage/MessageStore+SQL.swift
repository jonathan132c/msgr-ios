import Foundation
import GRDB
import MsgrCore

/// `MessageStore`'s SQL: every statement runs inside a transaction the public API opened on the one database queue.
extension MessageStore {
    // MARK: - Apply

    static func apply(
        _ content: IncomingContent,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        switch content {
        case let .text(timestamp, body, quote, profileKey, timer):
            try applyText(
                IncomingText(
                    timestamp: timestamp, body: body, quote: quote,
                    profileKey: profileKey, expireTimerSeconds: timer
                ),
                from: source,
                db: db
            )
        case let .attachment(timestamp, body, attachments, timer):
            try applyAttachment(
                IncomingAttachment(
                    timestamp: timestamp,
                    body: body,
                    attachments: attachments,
                    expireTimerSeconds: timer
                ),
                from: source,
                db: db
            )
        case let .receipt(type, timestamps):
            try applyReceipt(type, timestamps: timestamps, from: source, db: db)
        case let .typing(started):
            try applyTyping(started: started, from: source, db: db)
        case let .unsupported(timestamp):
            try applyUnsupported(timestamp: timestamp, from: source, db: db)
        case let .undecryptable(timestamp):
            try applyUndecryptable(timestamp: timestamp, from: source, db: db)
        case let .timerUpdate(timestamp, seconds):
            try applyTimerUpdate(timestamp: timestamp, seconds: seconds, from: source, db: db)
        case let .groupText(groupID, timestamp, body, quote, timer):
            try applyGroupText(
                groupID: groupID,
                IncomingText(
                    timestamp: timestamp,
                    body: body,
                    quote: quote,
                    profileKey: nil,
                    expireTimerSeconds: timer
                ),
                from: source,
                db: db
            )
        case let .groupKey(groupID, key, revision):
            try applyGroupKey(groupID: groupID, key: key, revision: revision, from: source, db: db)
        case let .senderKeyDistribution(groupID):
            .senderKeyRecorded(groupID: groupID.lowercased())
        }
    }

    /// Inserts an incoming row, bumps the unread count and clears the peer's typing state. A shared profile key
    /// (MSGR-2.9-IOS) is learned in this same transaction, so it is never stored without the message that carried it
    /// (or the other way round); a key of the wrong length was already dropped by the content parser. The sender's
    /// timer is kept on the row with NO expiry: the countdown starts when this device reads it (`markRead`,
    /// MSGR-5.3-IOS).
    private static func applyText(
        _ text: IncomingText,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let conversationID = try directConversation(db, creatingFor: source.aci)
        if let profileKey = text.profileKey, profileKey.count == PeerProfileStore.keyLength {
            _ = try PeerProfileStore.learnProfileKey(db, aci: source.aci, key: profileKey)
        }
        let id = UUID().uuidString.lowercased()
        let quote = text.quote
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: text.timestamp,
                body: text.body,
                senderAci: source.aci,
                direction: .incoming,
                guid: source.guid,
                quoteTimestamp: quote?.timestamp,
                quoteAuthorAci: quote?.authorAci?.lowercased(),
                quoteText: quote?.text,
                expireTimerSeconds: DisappearingTimer.isOn(text.expireTimerSeconds)
                    ? DisappearingTimer.normalized(text.expireTimerSeconds) : nil,
                expiresAt: nil
            ),
            senderDeviceId: source.deviceId
        )
        try db.execute(
            sql: "UPDATE conversations SET unread_count = unread_count + 1 WHERE id = ?",
            arguments: [conversationID]
        )
        try db.execute(sql: "DELETE FROM conversation_typing WHERE conversation_id = ?", arguments: [conversationID])
        return .storedText(messageID: id, conversationID: conversationID)
    }

    /// Raises the matching outgoing rows of the sender's conversation, forward only.
    private static func applyReceipt(
        _ type: ReceiptType,
        timestamps: [Int64],
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let conversationID = try directConversation(db, of: source.aci) else { return .ignored }
        guard !timestamps.isEmpty else { return .receiptApplied(updated: 0) }
        let target: MessageStatus = type == .read ? .read : .delivered
        let lower = type == .read ? "('sent', 'delivered')" : "('sent')"
        var arguments: StatementArguments = [target.rawValue, conversationID]
        arguments += StatementArguments(timestamps)
        try db.execute(
            sql: """
            UPDATE messages SET status = ?
            WHERE conversation_id = ? AND direction = 'outgoing' AND (status IS NULL OR status IN \(lower))
                AND timestamp IN (\(placeholders(timestamps.count)))
            """,
            arguments: arguments
        )
        return .receiptApplied(updated: db.changesCount)
    }

    /// Sets (`started`, at the receive time) or clears the sender's conversation typing state.
    private static func applyTyping(
        started: Bool,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let conversationID = try directConversation(db, of: source.aci) else { return .ignored }
        if started {
            try db.execute(
                sql: """
                INSERT INTO conversation_typing (conversation_id, updated_at) VALUES (?, ?)
                ON CONFLICT (conversation_id) DO UPDATE SET updated_at = excluded.updated_at
                """,
                arguments: [conversationID, source.receivedAt]
            )
        } else {
            try db.execute(
                sql: "DELETE FROM conversation_typing WHERE conversation_id = ?",
                arguments: [conversationID]
            )
        }
        return .typingApplied
    }

    /// Keeps an unsupported document as a system row.
    private static func applyUnsupported(
        timestamp: Int64,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let id = try insertSystemRow(.unsupported, timestamp: timestamp, from: source, db: db)
        return .storedUnsupported(messageID: id)
    }

    /// Records an envelope that failed to decrypt as an Undecryptable system row (no body, no unread bump).
    private static func applyUndecryptable(
        timestamp: Int64,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let id = try insertSystemRow(.undecryptable, timestamp: timestamp, from: source, db: db)
        return .storedUndecryptable(messageID: id)
    }

    /// Inserts a body-less incoming system row of `type` in the sender's direct conversation (created when absent).
    private static func insertSystemRow(
        _ type: SystemMessageType,
        timestamp: Int64,
        from source: EnvelopeSource,
        db: Database
    ) throws -> String {
        let conversationID = try directConversation(db, creatingFor: source.aci)
        let id = UUID().uuidString.lowercased()
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: timestamp,
                body: nil,
                kind: .system,
                senderAci: source.aci,
                direction: .incoming,
                guid: source.guid,
                systemType: type
            ),
            senderDeviceId: source.deviceId
        )
        return id
    }

    // MARK: - Rows

    /// The direct conversation with `aci` (lowercased), or nil.
    static func directConversation(_ db: Database, of aci: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: "SELECT id FROM conversations WHERE kind = 'direct' AND recipient_aci = ?",
            arguments: [aci]
        )
    }

    /// The direct conversation with `aci` (lowercased), created when none exists: with the default timer for new
    /// chats, titled with the peer's known name (MSGR-2.9-IOS `PeerProfileStore`), untitled when none is known.
    static func directConversation(_ db: Database, creatingFor aci: String) throws -> String {
        if let existing = try directConversation(db, of: aci) {
            return existing
        }
        let id = UUID().uuidString.lowercased()
        try db.execute(
            sql: """
            INSERT INTO conversations (id, kind, recipient_aci, timer_seconds)
            VALUES (?, 'direct', ?, \(defaultTimerSQL))
            """,
            arguments: [id, aci]
        )
        try PeerProfileStore.refreshTitle(db, aci: aci)
        return id
    }

    static func conversationExists(_ db: Database, _ id: String) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM conversations WHERE id = ?)", arguments: [id]) ?? false
    }

    /// Inserts `message`. `exclude_from_backup` is derived here, for every writer: 1 when the conversation's timer or
    /// the message's own is set and under 1 day (`DisappearingTimer.excludesFromBackup`, MSGR-5.3-IOS).
    static func insert(_ db: Database, _ message: NewMessage, senderDeviceId: Int? = nil) throws {
        let timer = try timerSeconds(db, message.conversationID)
        try insert(db, message, senderDeviceId: senderDeviceId, conversationTimer: timer)
    }

    /// `insert` for a writer that already read the chat's timer in this transaction (MSGR-11.25-IOS: the send path).
    static func insert(_ db: Database, _ message: NewMessage, senderDeviceId: Int?, conversationTimer: Int?) throws {
        let excludeFromBackup = DisappearingTimer.excludesFromBackup(timerSeconds: conversationTimer)
            || DisappearingTimer.excludesFromBackup(timerSeconds: message.expireTimerSeconds)
        try db.execute(
            sql: """
            INSERT INTO messages (
                id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status, quote_timestamp,
                quote_author_aci, quote_text, kind, direction, system_type, expire_timer_seconds, expires_at,
                exclude_from_backup
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                message.id,
                message.conversationID,
                message.guid,
                message.senderAci,
                senderDeviceId,
                message.timestamp,
                message.body,
                message.status?.rawValue,
                message.quoteTimestamp,
                message.quoteAuthorAci,
                message.quoteText,
                message.kind.rawValue,
                message.direction.rawValue,
                message.systemType?.rawValue,
                message.expireTimerSeconds,
                message.expiresAt,
                excludeFromBackup ? 1 : 0,
            ]
        )
    }

    // MARK: - Snapshot

    /// SQL for "the peer of conversation `c` is verified" (MSGR-2.7-IOS): a direct conversation whose recipient has at
    /// least one `identity_keys` row and no row that is not `IdentityTrust.verified` (1). Shared by the conversation
    /// snapshot and the chat list, so the header and the row badge can never disagree. Reading `identity_keys` here
    /// also makes both live observations track it, so a trust change redraws the badge.
    static let verifiedSQL = """
    (c.kind = 'direct'
        AND EXISTS (SELECT 1 FROM identity_keys k WHERE k.address = c.recipient_aci)
        AND NOT EXISTS (SELECT 1 FROM identity_keys k WHERE k.address = c.recipient_aci AND k.trust != 1))
    """

    /// The conversation's row, typing state and its newest `limit` messages, oldest first (timestamp, then insertion
    /// order). Each quote author is resolved here: `peer` when the quote names the conversation's peer, `me` only when
    /// a local OUTGOING row of this conversation has the quoted timestamp, `unknown` otherwise.
    static func fetchSnapshot(
        _ db: Database,
        _ conversationID: String,
        limit: Int = conversationWindow
    ) throws -> ConversationSnapshot? {
        guard let conversation = try fetchConversationRow(db, conversationID) else { return nil }
        let typingSince = try Int64.fetchOne(
            db,
            sql: "SELECT updated_at FROM conversation_typing WHERE conversation_id = ?",
            arguments: [conversationID]
        )
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT * FROM (
                SELECT m.id, m.direction, m.kind, m.system_type, m.timestamp, m.body, m.status, m.quote_timestamp,
                    m.quote_text, m.rowid AS row_order, \(groupSenderNameSQL) AS sender_name,
                    CASE
                        WHEN m.quote_timestamp IS NULL THEN NULL
                        WHEN m.quote_author_aci = c.recipient_aci THEN 'peer'
                        WHEN EXISTS (
                            SELECT 1 FROM messages o
                            WHERE o.conversation_id = m.conversation_id AND o.direction = 'outgoing'
                                AND o.timestamp = m.quote_timestamp
                        ) THEN 'me'
                        ELSE 'unknown'
                    END AS quote_author
                FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.conversation_id = ?
                ORDER BY m.timestamp DESC, m.rowid DESC
                LIMIT ?
            )
            ORDER BY timestamp, row_order
            """,
            arguments: [conversationID, limit]
        )
        let attachments = try descriptors(db, messageIDs: rows.map { row -> String in row["id"] })
        return try ConversationSnapshot(
            id: conversation["id"],
            title: conversation["title"],
            isVerified: conversation["is_verified"],
            timerSeconds: conversation["timer_seconds"],
            typingSince: typingSince,
            messages: rows.map { try message(from: $0, attachments: attachments) },
            safetyNumberChanged: conversation["safety_number_changed"],
            isGroup: (conversation["kind"] as String) == ConversationKind.group.rawValue
        )
    }

    /// The conversation's own row for the snapshot: id, title, timer, and the peer's verified / safety-number-changed
    /// flags (`IdentityTrust.changedUnverified` is 2).
    private static func fetchConversationRow(_ db: Database, _ conversationID: String) throws -> Row? {
        try Row.fetchOne(
            db,
            sql: """
            SELECT c.id, c.kind, c.title, c.timer_seconds,
                \(verifiedSQL) AS is_verified,
                EXISTS (
                    SELECT 1 FROM identity_keys k WHERE k.address = c.recipient_aci AND k.trust = 2
                ) AS safety_number_changed
            FROM conversations c WHERE c.id = ?
            """,
            arguments: [conversationID]
        )
    }

    /// One `ConversationMessage` from a `fetchSnapshot` row; the quote author arrives resolved to me / peer / unknown,
    /// never an aci.
    private static func message(
        from row: Row,
        attachments: [String: [AttachmentDescriptor]]
    ) throws -> ConversationMessage {
        guard let direction = MessageDirection(rawValue: row["direction"]),
              let kind = MessageKind(rawValue: row["kind"])
        else { throw MsgrStorageError.corruptRecord }
        let systemRaw: String? = row["system_type"]
        let statusRaw: String? = row["status"]
        let quoteAuthor: String? = row["quote_author"]
        return try ConversationMessage(
            id: row["id"],
            direction: direction,
            kind: kind,
            systemType: systemRaw.flatMap(SystemMessageType.init(rawValue:)),
            timestamp: row["timestamp"],
            body: row["body"],
            status: statusRaw.flatMap(MessageStatus.init(rawValue:)),
            quote: quoteAuthor.map { raw in
                guard let author = QuoteAuthor(rawValue: raw) else { throw MsgrStorageError.corruptRecord }
                return QuotePreview(author: author, text: row["quote_text"])
            },
            senderName: row["sender_name"],
            attachments: attachments[row["id"]] ?? []
        )
    }
}
