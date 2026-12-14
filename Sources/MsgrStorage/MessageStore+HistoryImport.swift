import Foundation
import GRDB
import MsgrCore

/// What a validated history archive writes into the iPad's store (MSGR-32.14-IOS): the importer's output, already
/// checked against the decision and the media window. Conversations and messages are named as the phone's manifest
/// names them; `HistoryImportStore` maps them onto the iPad's own conversations.
public struct HistoryImportBatch: Equatable, Sendable {
    /// One manifest conversation. `id` is the phone's conversation id.
    public struct Conversation: Equatable, Sendable {
        public let id: String
        public let kind: ConversationKind
        public let title: String?
        public let peerAci: String?

        public init(id: String, kind: ConversationKind, title: String?, peerAci: String?) {
            self.id = id
            self.kind = kind
            self.title = title
            self.peerAci = peerAci
        }
    }

    /// One manifest text message with the media files already re-sealed into the attachment store.
    public struct Message: Equatable, Sendable {
        /// The phone's conversation id (`Conversation.id`).
        public let conversationID: String
        /// ms-epoch.
        public let timestamp: Int64
        public let direction: MessageDirection
        public let senderAci: String?
        public let body: String?
        /// `stored` attachments only: every one names a file in the encrypted attachment store.
        public let attachments: [NewAttachment]

        public init(
            conversationID: String,
            timestamp: Int64,
            direction: MessageDirection,
            senderAci: String?,
            body: String?,
            attachments: [NewAttachment]
        ) {
            self.conversationID = conversationID
            self.timestamp = timestamp
            self.direction = direction
            self.senderAci = senderAci
            self.body = body
            self.attachments = attachments
        }
    }

    /// When the import ran (ms-epoch): the marker's timestamp.
    public let importedAt: Int64
    public let conversations: [Conversation]
    public let messages: [Message]

    public init(importedAt: Int64, conversations: [Conversation], messages: [Message]) {
        self.importedAt = importedAt
        self.conversations = conversations
        self.messages = messages
    }
}

/// How `HistoryImportStore.importHistory` ended. Payload-free.
public enum HistoryImportResult: Equatable, Sendable {
    /// The batch committed with its marker. `skipped` counts messages not written: a group the iPad has no
    /// conversation for, a conversation id another kind owns, and a message live delivery already stored.
    /// `unreferencedFiles` are the attachment-store file ids of those skipped messages' media: nothing points at them,
    /// so the caller deletes them.
    case imported(messages: Int, skipped: Int, unreferencedFiles: [String])
    /// A `history-import` marker exists already: at most one import per installation. Nothing was written.
    case alreadyImported
    /// The `initial-state` completion marker is missing: the history never lands before the initial state. Nothing
    /// was written.
    case initialStateMissing
}

/// Writes a linked device's history import over the encrypted database (MSGR-32.14-IOS, docs/history-transfer.md
/// "Consumer").
///
/// Invariants:
/// - ONE write transaction: conversations, messages, attachment rows and the `history-import` marker commit together
///   or not at all; any throw rolls everything back. The marker is written LAST.
/// - The order is re-derived HERE, not trusted from the caller: without the `initial-state` row of
///   `account_state_versions` (`LinkedStateImportStore`'s completion marker) nothing is written.
/// - At most one import per installation: an existing `history-import` row (its value is the archive id) makes every
///   later call `alreadyImported`. No new table, no migration.
/// - Conversations merge onto the iPad's own: Note to Self onto `ConversationStore.noteToSelfID`; a direct chat onto
///   the conversation with that peer, else onto a same-id direct row, else a NEW direct conversation that stays a
///   message request (`pending`) until an imported outgoing message accepts it (the restore rule); a group onto the
///   same-id group row the initial state created — a group the iPad has no conversation for is skipped with its
///   messages and media, counted, never created (the manifest carries no group id or key).
/// - Imported messages never notify and never count as unread: `MessageStore.insert` does not touch `unread_count`,
///   incoming rows are stored `read` (no receipt is owed) and outgoing ones `sent`. A message live delivery already
///   stored (same conversation, timestamp, direction and — incoming — sender) is skipped, never doubled.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class HistoryImportStore: Sendable {
    /// The `account_state_versions` key that records a completed import (`value` = the archive id).
    static let completionKey = "history-import"

    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// Whether a history import ever committed on this installation.
    public func isHistoryImported() throws(MsgrStorageError) -> Bool {
        do {
            return try database.queue.read { db in
                try AccountStateVersions.value(db, key: Self.completionKey) != nil
            }
        } catch {
            throw .readFailed
        }
    }

    /// Writes `batch` and the marker for `archiveId`, in one transaction.
    public func importHistory(
        _ batch: HistoryImportBatch,
        archiveId: String
    ) throws(MsgrStorageError) -> HistoryImportResult {
        do {
            return try database.queue.write { db in
                guard try AccountStateVersions.value(db, key: LinkedStateImportStore.completionKey) != nil else {
                    return .initialStateMissing
                }
                guard try AccountStateVersions.value(db, key: Self.completionKey) == nil else {
                    return .alreadyImported
                }
                let targets = try Self.targets(for: batch.conversations, db: db)
                var written = 0
                var skipped = 0
                var unreferenced: [String] = []
                for message in batch.messages {
                    if let target = targets[message.conversationID], try Self.write(message, into: target, db: db) {
                        written += 1
                    } else {
                        skipped += 1
                        unreferenced += message.attachments.compactMap { $0.localFile?.fileID }
                    }
                }
                try db.execute(
                    sql: """
                    INSERT INTO account_state_versions (key, timestamp, value) VALUES (?, ?, ?)
                    ON CONFLICT (key) DO UPDATE SET timestamp = excluded.timestamp, value = excluded.value
                    """,
                    arguments: [Self.completionKey, batch.importedAt, archiveId]
                )
                return .imported(messages: written, skipped: skipped, unreferencedFiles: unreferenced)
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    // MARK: - Conversations

    /// The iPad's conversation id for each manifest conversation it can place (a skipped one has no entry).
    private static func targets(
        for conversations: [HistoryImportBatch.Conversation],
        db: Database
    ) throws -> [String: String] {
        var targets: [String: String] = [:]
        for conversation in conversations {
            if let id = try target(for: conversation, db: db) {
                targets[conversation.id] = id
            }
        }
        return targets
    }

    private static func target(for conversation: HistoryImportBatch.Conversation, db: Database) throws -> String? {
        switch conversation.kind {
        case .noteToSelf:
            try db.execute(
                sql: "INSERT OR IGNORE INTO conversations (id, kind, title, pinned) VALUES (?, 'noteToSelf', ?, 1)",
                arguments: [ConversationStore.noteToSelfID, ConversationStore.noteToSelfTitle]
            )
            return ConversationStore.noteToSelfID
        case .group:
            return try sameIDRow(db, id: conversation.id, kind: .group)
        case .direct:
            guard let aci = conversation.peerAci?.lowercased(), UUID(uuidString: aci) != nil else { return nil }
            if let existing = try MessageStore.directConversation(db, of: aci) {
                return existing
            }
            if try MessageStore.conversationExists(db, conversation.id) {
                // The id is taken by a conversation that is not this peer's: never write into it.
                return nil
            }
            try db.execute(
                sql: """
                INSERT INTO conversations (id, kind, recipient_aci, title, request_state)
                VALUES (?, 'direct', ?, ?, 'pending')
                """,
                arguments: [conversation.id, aci, conversation.title.flatMap { $0.isEmpty ? nil : $0 }]
            )
            try PeerProfileStore.refreshTitle(db, aci: aci)
            return conversation.id
        }
    }

    private static func sameIDRow(_ db: Database, id: String, kind: ConversationKind) throws -> String? {
        try String.fetchOne(
            db,
            sql: "SELECT id FROM conversations WHERE id = ? AND kind = ?",
            arguments: [id, kind.rawValue]
        )
    }

    // MARK: - Messages

    /// Writes one message; false when live delivery already stored it.
    private static func write(
        _ message: HistoryImportBatch.Message,
        into conversationID: String,
        db: Database
    ) throws -> Bool {
        let sender = message.direction == .incoming ? message.senderAci?.lowercased() : nil
        let duplicate = try Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS (
                SELECT 1 FROM messages WHERE conversation_id = ? AND timestamp = ? AND direction = ? AND kind = 'text'
                    AND COALESCE(sender_aci, '') = COALESCE(?, '')
            )
            """,
            arguments: [conversationID, message.timestamp, message.direction.rawValue, sender]
        ) ?? false
        guard !duplicate else { return false }
        let id = UUID().uuidString.lowercased()
        try MessageStore.insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: message.timestamp,
                body: message.body,
                senderAci: sender,
                direction: message.direction,
                status: message.direction == .incoming ? .read : .sent
            )
        )
        try MessageStore.insertAttachments(db, messageID: id, message.attachments)
        if message.direction == .outgoing {
            try db.execute(
                sql: "UPDATE conversations SET request_state = 'accepted' WHERE id = ? AND request_state = 'pending'",
                arguments: [conversationID]
            )
        }
        return true
    }
}
