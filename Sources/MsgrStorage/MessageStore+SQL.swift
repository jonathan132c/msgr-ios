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
        case let .text(timestamp, body, quote, profileKey, timer, preview, story):
            try applyText(
                IncomingText(
                    timestamp: timestamp, body: body, quote: quote,
                    profileKey: profileKey, expireTimerSeconds: timer, linkPreview: preview, story: story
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
        case .reaction, .edit, .pin, .accountState, .storyReaction:
            // MSGR-7.5-IOS: `MessageStore.apply` routes `.accountState` itself (with its file remover).
            try applyInteraction(content, from: source, db: db)
        case let .timerUpdate(timestamp, seconds):
            try applyTimerUpdate(timestamp: timestamp, seconds: seconds, from: source, db: db)
        case .groupText, .groupKey, .senderKeyDistribution:
            try applyGroupContent(content, from: source, db: db)
        case let .sentText(destinationAci, timestamp, body, quote, timer, preview):
            try applySentText(
                IncomingText(
                    timestamp: timestamp, body: body, quote: quote,
                    profileKey: nil, expireTimerSeconds: timer,
                    linkPreview: preview.map {
                        NewLinkPreview(url: $0.url, title: $0.title, description: $0.description, thumbnail: nil)
                    }
                ),
                to: destinationAci,
                from: source,
                db: db
            )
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
        // MSGR-5.13-IOS: the card commits with its text; a thumbnail is a `pending` file, so the text is reported as
        // an attachment message and the caller's downloader fetches it after the ack. MSGR-23.6-IOS: so does the story
        // a reply to this account's story names (which one, and what of it shows).
        try text.linkPreview.map { try insertLinkPreview(db, messageID: id, $0) }
        try text.story.map { try setStory(db, messageID: id, $0) }
        try db.execute(
            sql: "UPDATE conversations SET unread_count = unread_count + 1 WHERE id = ?",
            arguments: [conversationID]
        )
        try db.execute(sql: "DELETE FROM conversation_typing WHERE conversation_id = ?", arguments: [conversationID])
        if text.linkPreview?.thumbnail?.state == .pending {
            return .storedAttachment(messageID: id, conversationID: conversationID)
        }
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
    static func insertSystemRow(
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
    /// chats, titled with the peer's known name (MSGR-2.9-IOS `PeerProfileStore`), untitled when none is known. Only
    /// the RECEIVE path creates through here, so a conversation it creates is a message request (MSGR-5.7-IOS): an
    /// incoming envelope from an aci with no conversation — and so no message this device ever sent it — is
    /// `pending`. A conversation the user starts is created by `ConversationStore.openOrCreateDirectConversation`,
    /// `accepted`.
    static func directConversation(_ db: Database, creatingFor aci: String) throws -> String {
        if let existing = try directConversation(db, of: aci) {
            return existing
        }
        let id = UUID().uuidString.lowercased()
        try db.execute(
            sql: """
            INSERT INTO conversations (id, kind, recipient_aci, request_state, timer_seconds)
            VALUES (?, 'direct', ?, 'pending', \(defaultTimerSQL))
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

    /// SQL columns for "the token of conversation `c`'s peer's profile picture" (MSGR-2.15-IOS): the peer's aci, its
    /// `profile_version` and the picture's byte length (NULL without a picture) for a direct conversation, NULL for
    /// groups and note to self — never the BLOB itself, which `PeerAvatarCache.resolve` loads only when the token
    /// changed. Shared by the conversation snapshot and the chat list, so the header and the row can never show
    /// different pictures; reading `peer_profiles.avatar` (through `length`) here also makes both live observations
    /// track it, so a fetched (or changed) picture redraws both without a relaunch.
    static let peerAvatarTokenSQL = """
    (SELECT p.aci FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci) AS peer_aci,
        (SELECT p.profile_version FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
            AS peer_profile_version,
        (SELECT length(p.avatar) FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
            AS peer_avatar_length
    """

    /// The conversation's row, typing state and its newest `limit` messages, oldest first (timestamp, then insertion
    /// order). Each quote author is resolved here: `peer` when the quote names the conversation's peer, `me` only when
    /// a local OUTGOING row of this conversation has the quoted timestamp, `unknown` otherwise. The peer's picture
    /// comes through `avatars` (a fresh, empty cache reads it directly).
    static func fetchSnapshot(
        _ db: Database,
        _ conversationID: String,
        limit: Int = conversationWindow,
        avatars: PeerAvatarCache = PeerAvatarCache()
    ) throws -> ConversationSnapshot? {
        guard let conversation = try fetchConversationRow(db, conversationID) else { return nil }
        let typingSince = try Int64.fetchOne(
            db,
            sql: "SELECT updated_at FROM conversation_typing WHERE conversation_id = ?",
            arguments: [conversationID]
        )
        let rows = try Row.fetchAll(db, sql: snapshotRowsSQL, arguments: [conversationID, limit])
        let ids = rows.map { row -> String in row["id"] }
        let reactions = try fetchReactions(db, messageIDs: ids)
        let attachments = try descriptors(db, messageIDs: ids)
        let previews = try linkPreviews(db, messageIDs: ids)
        guard let requestState = ConversationRequestState(rawValue: conversation["request_state"]) else {
            throw MsgrStorageError.corruptRecord
        }
        let kind: String = conversation["kind"]
        return try ConversationSnapshot(
            id: conversation["id"],
            title: conversation["title"],
            isVerified: conversation["is_verified"],
            timerSeconds: conversation["timer_seconds"],
            typingSince: typingSince,
            messages: rows.map { row in
                let id: String = row["id"]
                return try snapshotMessage(
                    from: row,
                    reactions: reactions[id] ?? [],
                    attachments: attachments[id] ?? [],
                    linkPreview: previews[id]
                )
            },
            safetyNumberChanged: conversation["safety_number_changed"],
            pinnedMessageIDs: fetchPinnedIDs(db, conversationID),
            requestState: requestState,
            isBlocked: conversation["blocked"],
            isGroup: kind == ConversationKind.group.rawValue,
            peerAvatar: avatars.resolve(db, conversation),
            isMuted: conversation["muted"],
            profileName: nonBlank(conversation["peer_profile_name"]),
            username: nonBlank(conversation["peer_username"]),
            nickname: nonBlank(conversation["peer_nickname"]),
            contactName: nonBlank(conversation["peer_contact_name"]),
            chatBackground: conversation["chat_background"]
        )
    }

    /// The conversation's own row for the snapshot: id, title, timer, the muted flag (v19), the peer's verified /
    /// safety-number-changed flags (`IdentityTrust.changedUnverified` is 2) and, for a direct conversation, the peer's
    /// profile name, username (MSGR-18.2-IOS), nickname and address-book contact name (MSGR-18.5-IOS) — read here, so
    /// the live observation tracks
    /// `peer_profiles` and a fetched name reaches the contact profile without a relaunch.
    private static func fetchConversationRow(_ db: Database, _ conversationID: String) throws -> Row? {
        try Row.fetchOne(
            db,
            sql: """
            SELECT c.id, c.kind, c.title, c.timer_seconds, c.request_state, c.blocked, c.muted, c.chat_background,
                \(verifiedSQL) AS is_verified,
                \(peerAvatarTokenSQL),
                (SELECT p.name FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
                    AS peer_profile_name,
                (SELECT p.username FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
                    AS peer_username,
                (SELECT p.nickname FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
                    AS peer_nickname,
                (SELECT p.contact_name FROM peer_profiles p WHERE c.kind = 'direct' AND p.aci = c.recipient_aci)
                    AS peer_contact_name,
                EXISTS (
                    SELECT 1 FROM identity_keys k WHERE k.address = c.recipient_aci AND k.trust = 2
                ) AS safety_number_changed
            FROM conversations c WHERE c.id = ?
            """,
            arguments: [conversationID]
        )
    }
}
