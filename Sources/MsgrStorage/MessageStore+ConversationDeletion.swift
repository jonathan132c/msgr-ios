import GRDB

public extension MessageStore {
    /// Deletes the local conversation, then removes its attachment files and returns its notification targets.
    func deleteConversationForMe(_ id: String) throws(MsgrStorageError) -> [String] {
        try removeConversation(id: id, directPeer: nil, cutoff: Int64.max)
    }

    /// Removes the history through the disband cutoff and records it in the same transaction.
    func applyDirectDisband(peer: String, cutoff: Int64) throws(MsgrStorageError) -> [String] {
        guard cutoff >= 0 else { throw .writeFailed }
        return try removeConversation(id: nil, directPeer: peer.lowercased(), cutoff: cutoff)
    }

    private func removeConversation(
        id: String?, directPeer: String?, cutoff: Int64
    ) throws(MsgrStorageError) -> [String] {
        let removed = try write { db -> ([String], [(messageID: String, fileIDs: [String])]) in
            var conversation = id
            if let directPeer {
                if try Self.disbanded(db, peer: directPeer, at: cutoff) {
                    return ([], [])
                }
                try db.execute(
                    sql: "REPLACE INTO direct_disbands (peer, cutoff) VALUES (?, ?)",
                    arguments: [directPeer, cutoff]
                )
                conversation = try Self.directConversation(db, of: directPeer)
            }
            guard let conversation else { return ([], []) }
            return try Self.removeHistory(db, conversation: conversation, through: cutoff)
        }
        for entry in removed.1 {
            attachmentFiles.removeAttachmentFiles(messageID: entry.messageID, fileIDs: entry.fileIDs)
        }
        return removed.0
    }
}

extension MessageStore {
    static func disbanded(_ db: Database, peer: String, at timestamp: Int64) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM direct_disbands WHERE peer = ? AND cutoff >= ?)",
            arguments: [peer.lowercased(), timestamp]
        ) == true
    }

    private static func removeHistory(
        _ db: Database, conversation: String, through cutoff: Int64
    ) throws -> ([String], [(messageID: String, fileIDs: [String])]) {
        let predicate = "conversation_id = ? AND timestamp <= ?"
        let args: StatementArguments = [conversation, cutoff]
        let ids = try String.fetchAll(db, sql: "SELECT id FROM messages WHERE \(predicate)", arguments: args)
        let files = try ConversationStore.localFiles(conversationID: conversation, db: db, through: cutoff)
        try db.execute(
            sql: "DELETE FROM extension_notified WHERE message_id IN (SELECT id FROM messages WHERE \(predicate))",
            arguments: args
        )
        let keepConversation = try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM messages WHERE conversation_id = ? AND timestamp > ?)",
            arguments: args
        ) == true
        if keepConversation {
            try db.execute(
                sql: """
                UPDATE messages SET quote_text = NULL, quote_timestamp = NULL, quote_author_aci = NULL
                WHERE conversation_id = ? AND quote_timestamp <= ?
                """,
                arguments: args
            )
            try db.execute(sql: "DELETE FROM messages WHERE \(predicate)", arguments: args)
            try db.execute(
                sql: """
                UPDATE conversations SET draft = NULL, unread_count = (
                    SELECT count(*) FROM messages
                    WHERE conversation_id = conversations.id AND direction = 'incoming'
                    AND (status IS NULL OR status != 'read')
                ) WHERE id = ?
                """,
                arguments: [conversation]
            )
        } else {
            try AccountStateVersions.prune(db, conversationID: conversation)
            try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [conversation])
        }
        return (ids, files)
    }

    static func apply(
        _ content: IncomingContent, from source: EnvelopeSource, db: Database
    ) throws -> IncomingApplyOutcome {
        if try predatesDisband(db, content: content, source: source) {
            return .ignored
        }
        return try applyIncoming(content, from: source, db: db)
    }

    private static func predatesDisband(
        _ db: Database, content: IncomingContent, source: EnvelopeSource
    ) throws -> Bool {
        switch content {
        case let .sentText(peer, timestamp, _, _, _, _):
            try disbanded(db, peer: peer, at: timestamp)
        case let .text(timestamp, _, _, _, _, _, _, _),
             let .attachment(timestamp, _, _, _),
             let .timerUpdate(timestamp, _),
             let .unsupported(timestamp),
             let .undecryptable(timestamp):
            try disbanded(db, peer: source.aci, at: timestamp)
        default:
            false
        }
    }
}
