import Foundation
import GRDB
import MsgrCore

/// Attachment messages (MSGR-5.5-IOS): the `attachments` child rows (v8) of a kind-'text' message whose body is the
/// optional caption.
///
/// Invariants:
/// - An incoming attachment message and its `pending` file rows commit in the SAME `apply` transaction as the envelope
///   guid; nothing is downloaded inside it.
/// - A transport key is kept only while its row is `pending`: `markStored` and `markFailed` null it.
/// - `markConsumed` (view-once) nulls the file and its key; it is called only after the file itself was deleted.
/// - Keys never leave through the screen's API: `ConversationMessage.attachments` are `AttachmentDescriptor`s.
public extension MessageStore {
    // MARK: - Writes

    /// Inserts a pending outgoing attachment message (status NULL) with `attachments` in order, and returns its id.
    /// Like `insertOutgoing`, a disappearing-message timer on the conversation (MSGR-5.3-IOS) is kept on the row, which
    /// expires `timer` after `timestamp`; `deleteExpired` then removes the row and its stored files.
    @discardableResult
    func insertOutgoingAttachment(
        conversationID: String,
        body: String?,
        attachments: [NewAttachment],
        timestamp: Int64
    ) throws(MsgrStorageError) -> String {
        let id = UUID().uuidString.lowercased()
        try write { db in
            guard try Self.conversationExists(db, conversationID) else { throw MsgrStorageError.conversationNotFound }
            let videoLifetime = attachments.expireAfterSendSeconds
            let timer = try videoLifetime ?? Self.timerSeconds(db, conversationID)
            try Self.insert(
                db,
                NewMessage(
                    id: id,
                    conversationID: conversationID,
                    timestamp: timestamp,
                    body: body,
                    direction: .outgoing,
                    expireTimerSeconds: timer,
                    expiresAt: ExpiryRule.outgoingExpiry(sentAt: Self.date(timestamp), timerSeconds: timer)
                        .map(Self.milliseconds)
                ),
                alwaysExcludeFromBackup: videoLifetime != nil
            )
            try Self.insertAttachments(db, messageID: id, attachments)
        }
        return id
    }

    /// The file `position` of `messageID` is now in the store at `file`: the row becomes `stored` and its transport
    /// key and nonce are dropped. False (nothing written) when the row is no longer `pending`, so the caller deletes
    /// the file it just wrote.
    @discardableResult
    func markStored(messageID: String, position: Int, file: AttachmentLocalFile) throws(MsgrStorageError) -> Bool {
        try write { db in
            try db.execute(
                sql: """
                UPDATE attachments
                SET state = 'stored', local_file = ?, file_key = ?, file_nonce = ?, transport_key = NULL,
                    transport_nonce = NULL
                WHERE message_id = ? AND position = ? AND state = 'pending'
                """,
                arguments: [file.fileID, file.key, file.nonce, messageID, position]
            )
            return db.changesCount > 0
        }
    }

    /// MSGR-31.14-IOS: an outgoing file stored before its upload (a camera send writes every picked chat's row first)
    /// now names the object-store id the upload minted. Only a row with no id yet is changed.
    func setUploadedRemoteID(messageID: String, position: Int, remoteID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE attachments SET remote_id = ? WHERE message_id = ? AND position = ? AND remote_id IS NULL",
                arguments: [remoteID, messageID, position]
            )
        }
    }

    /// The download's digest or tag did not verify: the row becomes `failed` and its transport key is dropped.
    func markFailed(messageID: String, position: Int) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                UPDATE attachments SET state = 'failed', transport_key = NULL, transport_nonce = NULL
                WHERE message_id = ? AND position = ? AND state = 'pending'
                """,
                arguments: [messageID, position]
            )
        }
    }

    /// A view-once file was shown and deleted: its row becomes `consumed`, without a file or a key. False when the
    /// row is not a stored view-once file (already consumed, or not view-once).
    @discardableResult
    func markConsumed(messageID: String, position: Int) throws(MsgrStorageError) -> Bool {
        try write { db in
            try db.execute(
                sql: """
                UPDATE attachments
                SET state = 'consumed', local_file = NULL, file_key = NULL, file_nonce = NULL
                WHERE message_id = ? AND position = ? AND view_once = 1 AND state = 'stored'
                """,
                arguments: [messageID, position]
            )
            return db.changesCount > 0
        }
    }

    /// Stores a voice message's computed bars.
    func setWaveform(messageID: String, position: Int, bars: [UInt8]) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE attachments SET waveform = ? WHERE message_id = ? AND position = ?",
                arguments: [Data(bars), messageID, position]
            )
        }
    }

    // MARK: - Reads

    /// Every incoming file still waiting for its download (oldest message first), optionally in one conversation.
    func pendingDownloads(conversationID: String? = nil) throws(MsgrStorageError) -> [AttachmentRecord] {
        try read { db in
            var sql = Self.recordSelect + """
             WHERE a.state = 'pending' AND m.direction = 'incoming' AND a.remote_id IS NOT NULL
                AND a.transport_key IS NOT NULL
            """
            var arguments: StatementArguments = []
            if let conversationID {
                sql += " AND m.conversation_id = ?"
                arguments += [conversationID]
            }
            sql += " ORDER BY m.timestamp, m.rowid, a.position"
            return try Row.fetchAll(db, sql: sql, arguments: arguments).map(Self.record(from:))
        }
    }

    /// The files of `messageID`, in order (empty for an unknown message or a text).
    func attachments(messageID: String) throws(MsgrStorageError) -> [AttachmentRecord] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: Self.recordSelect + " WHERE a.message_id = ? ORDER BY a.position",
                arguments: [messageID]
            ).map(Self.record(from:))
        }
    }

    /// The file `position` of `messageID`; throws `.messageNotFound` when there is none.
    func attachment(messageID: String, position: Int) throws(MsgrStorageError) -> AttachmentRecord {
        let found = try attachments(messageID: messageID).first { $0.position == position }
        guard let found else { throw .messageNotFound }
        return found
    }
}

// MARK: - SQL

extension MessageStore {
    static let recordSelect = """
    SELECT a.message_id, a.position, m.direction, a.remote_id, a.content_type, a.file_name, a.size, a.duration_ms,
        a.view_once, a.digest, a.transport_key, a.transport_nonce, a.local_file, a.file_key, a.file_nonce, a.state,
        a.waveform
    FROM attachments a JOIN messages m ON m.id = a.message_id
    """

    /// Inserts an incoming attachment message (the caption as its body) with its `pending` files, bumps the unread
    /// count and clears the peer's typing state — inside `apply`'s transaction. As for a text, the sender's timer is
    /// kept on the row and starts on read. A picked video carries a deadline that starts at send time.
    static func applyAttachment(
        _ message: IncomingAttachment,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let expiry = message.expiry(receivedAt: source.receivedAt)
        if let expiry, expiry <= source.receivedAt {
            return .ignored
        }
        let conversationID = try directConversation(db, creatingFor: source.aci)
        let id = UUID().uuidString.lowercased()
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: message.timestamp,
                body: message.body,
                senderAci: source.aci,
                direction: .incoming,
                guid: source.guid,
                expireTimerSeconds: DisappearingTimer.isOn(message.expireTimerSeconds)
                    ? DisappearingTimer.normalized(message.expireTimerSeconds) : nil,
                expiresAt: expiry
            ),
            senderDeviceId: source.deviceId,
            alwaysExcludeFromBackup: expiry != nil
        )
        try insertAttachments(db, messageID: id, message.attachments)
        try db.execute(
            sql: "UPDATE conversations SET unread_count = unread_count + 1 WHERE id = ?",
            arguments: [conversationID]
        )
        try db.execute(sql: "DELETE FROM conversation_typing WHERE conversation_id = ?", arguments: [conversationID])
        return .storedAttachment(messageID: id, conversationID: conversationID)
    }

    /// Inserts `attachments` in order from `firstPosition`; `role` is `fileRole` for an ordinary file and
    /// `linkPreviewRole` for a card's thumbnail (MSGR-5.13-IOS).
    static func insertAttachments(
        _ db: Database,
        messageID: String,
        _ attachments: [NewAttachment],
        role: String = MessageStore.fileRole,
        firstPosition: Int = 0
    ) throws {
        for (offset, attachment) in attachments.enumerated() {
            try db.execute(
                sql: """
                INSERT INTO attachments (
                    message_id, position, remote_id, content_type, file_name, size, duration_ms, width, height,
                    view_once, digest, transport_key, transport_nonce, local_file, file_key, file_nonce, state, role
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    messageID, firstPosition + offset, attachment.remoteID?.lowercased(), attachment.contentType,
                    attachment.fileName, attachment.size, attachment.durationMs, attachment.width,
                    attachment.height, attachment.viewOnce, attachment.digest, attachment.transportKey,
                    attachment.transportNonce, attachment.localFile?.fileID, attachment.localFile?.key,
                    attachment.localFile?.nonce, attachment.state.rawValue, role,
                ]
            )
        }
    }

    /// `count` comma-separated `?` bind markers for an `IN (...)` list.
    static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    /// The descriptors of `messageIDs`' files, by message id, each list in document order. Only ordinary files: a
    /// link-preview thumbnail (MSGR-5.13-IOS) belongs to its card, never to the bubble's attachments.
    static func descriptors(_ db: Database, messageIDs: [String]) throws -> [String: [AttachmentDescriptor]] {
        guard !messageIDs.isEmpty else { return [:] }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT message_id, position, content_type, file_name, size, duration_ms, width, height, view_once, state,
                waveform
            FROM attachments WHERE role = '\(fileRole)' AND message_id IN (\(placeholders(messageIDs.count)))
            ORDER BY message_id, position
            """,
            arguments: StatementArguments(messageIDs)
        )
        var byMessage: [String: [AttachmentDescriptor]] = [:]
        for row in rows {
            guard let state = AttachmentState(rawValue: row["state"]) else { throw MsgrStorageError.corruptRecord }
            let waveform: Data? = row["waveform"]
            byMessage[row["message_id"], default: []].append(
                AttachmentDescriptor(
                    position: row["position"],
                    contentType: row["content_type"],
                    fileName: row["file_name"],
                    size: row["size"],
                    durationMs: row["duration_ms"],
                    width: row["width"],
                    height: row["height"],
                    viewOnce: row["view_once"],
                    state: state,
                    waveform: waveform.map { [UInt8]($0) }
                )
            )
        }
        return byMessage
    }

    static func record(from row: Row) throws -> AttachmentRecord {
        guard let state = AttachmentState(rawValue: row["state"]),
              let direction = MessageDirection(rawValue: row["direction"])
        else { throw MsgrStorageError.corruptRecord }
        let fileID: String? = row["local_file"]
        let fileKey: Data? = row["file_key"]
        let fileNonce: Data? = row["file_nonce"]
        let waveform: Data? = row["waveform"]
        var localFile: AttachmentLocalFile?
        if let fileID, let fileKey, let fileNonce {
            localFile = AttachmentLocalFile(fileID: fileID, key: fileKey, nonce: fileNonce)
        }
        return AttachmentRecord(
            messageID: row["message_id"],
            position: row["position"],
            direction: direction,
            remoteID: row["remote_id"],
            contentType: row["content_type"],
            fileName: row["file_name"],
            size: row["size"],
            durationMs: row["duration_ms"],
            viewOnce: row["view_once"],
            digest: row["digest"],
            transportKey: row["transport_key"],
            transportNonce: row["transport_nonce"],
            localFile: localFile,
            state: state,
            waveform: waveform.map { [UInt8]($0) }
        )
    }
}
