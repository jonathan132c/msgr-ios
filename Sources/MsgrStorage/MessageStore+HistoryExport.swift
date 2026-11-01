import Foundation
import GRDB
import MsgrCore

/// One conversation of a history export (MSGR-7.6-IOS). Carries the peer aci for a direct conversation so the linked
/// device files the history under the same peer; it never reaches a screen.
public struct HistoryExportConversation: Equatable, Sendable {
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

/// One text message of a history export: every `kind = 'text'` row, oldest first.
public struct HistoryExportMessage: Equatable, Sendable {
    public let id: String
    public let conversationID: String
    /// ms-epoch.
    public let timestamp: Int64
    public let direction: MessageDirection
    public let senderAci: String?
    /// The text or caption; nil for an attachment-only message.
    public let body: String?

    public init(
        id: String,
        conversationID: String,
        timestamp: Int64,
        direction: MessageDirection,
        senderAci: String?,
        body: String?
    ) {
        self.id = id
        self.conversationID = conversationID
        self.timestamp = timestamp
        self.direction = direction
        self.senderAci = senderAci
        self.body = body
    }
}

/// One eligible media file of a history export: a stored, non-view-once ordinary file of a message at or after the
/// cutoff (`HistoryTransferRules`). Carries its per-file key so the archiver can stream it; never reaches a screen.
public struct HistoryExportMedia: Equatable, Sendable {
    public let messageID: String
    public let position: Int
    public let contentType: String
    public let fileName: String?
    /// Plaintext bytes.
    public let size: Int64
    public let durationMs: Int64?
    public let localFile: AttachmentLocalFile

    public init(
        messageID: String,
        position: Int,
        contentType: String,
        fileName: String?,
        size: Int64,
        durationMs: Int64?,
        localFile: AttachmentLocalFile
    ) {
        self.messageID = messageID
        self.position = position
        self.contentType = contentType
        self.fileName = fileName
        self.size = size
        self.durationMs = durationMs
        self.localFile = localFile
    }
}

/// What a phone-approved history transfer carries, read in ONE read transaction so the three lists agree.
public struct HistoryExport: Equatable, Sendable {
    public let conversations: [HistoryExportConversation]
    public let messages: [HistoryExportMessage]
    public let media: [HistoryExportMedia]
    /// The first message timestamp whose media is carried (ms-epoch).
    public let mediaCutoff: Int64

    public init(
        conversations: [HistoryExportConversation],
        messages: [HistoryExportMessage],
        media: [HistoryExportMedia],
        mediaCutoff: Int64
    ) {
        self.conversations = conversations
        self.messages = messages
        self.media = media
        self.mediaCutoff = mediaCutoff
    }
}

public extension MessageStore {
    /// Every text message of every conversation (oldest first, then insertion order — a stable order, so a resumed
    /// archive lists each entry once) and exactly the eligible media of messages at or after `mediaCutoff`. Media
    /// older than the cutoff, pending, failed, consumed or view-once files and link-preview thumbnails stay on the
    /// phone. System rows are local notices and are not carried, nor are disappearing messages or their files
    /// (`notDisappearing`).
    func historyExport(mediaCutoff: Int64) throws(MsgrStorageError) -> HistoryExport {
        try read { db in
            try HistoryExport(
                conversations: Self.exportConversations(db),
                messages: Self.exportMessages(db),
                media: Self.exportMedia(db, cutoff: mediaCutoff),
                mediaCutoff: mediaCutoff
            )
        }
    }
}

extension MessageStore {
    /// A disappearing message (MSGR-5.3-IOS) never leaves the phone in a history transfer: the archive carries
    /// no timer, so a timed row would be permanent on the linked device. Out: any row counting down (`expires_at`
    /// set, even one already expired but not yet swept) or carrying a timer still waiting for its read; 0 is Off.
    static let notDisappearing = "m.expires_at IS NULL AND COALESCE(m.expire_timer_seconds, 0) = 0"

    /// Every conversation, its title through `ExportableTitle` (the rule the linked initial-state snapshot shares): a
    /// direct conversation titled only by the address-book contact name (MSGR-2.12-IOS) is carried with no title.
    static func exportConversations(_ db: Database) throws -> [HistoryExportConversation] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT c.id, c.kind, c.title, c.recipient_aci, \(ExportableTitle.peerColumns)
            FROM conversations c \(ExportableTitle.peerJoin)
            ORDER BY c.rowid
            """
        ).map { row throws -> HistoryExportConversation in
            guard let kind = ConversationKind(rawValue: row["kind"]) else { throw MsgrStorageError.corruptRecord }
            return HistoryExportConversation(
                id: row["id"],
                kind: kind,
                title: ExportableTitle.resolve(row),
                peerAci: row["recipient_aci"]
            )
        }
    }

    static func exportMessages(_ db: Database) throws -> [HistoryExportMessage] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT m.id, m.conversation_id, m.timestamp, m.direction, m.sender_aci, m.body FROM messages m
            WHERE m.kind = 'text' AND \(notDisappearing) ORDER BY m.timestamp, m.rowid
            """
        ).map { row throws -> HistoryExportMessage in
            guard let direction = MessageDirection(rawValue: row["direction"]) else {
                throw MsgrStorageError.corruptRecord
            }
            return HistoryExportMessage(
                id: row["id"],
                conversationID: row["conversation_id"],
                timestamp: row["timestamp"],
                direction: direction,
                senderAci: row["sender_aci"],
                body: row["body"]
            )
        }
    }

    /// The eligible files (`HistoryTransferRules.isEligibleMedia`, as SQL) of messages at or after `cutoff`.
    static func exportMedia(_ db: Database, cutoff: Int64) throws -> [HistoryExportMedia] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT a.message_id, a.position, a.content_type, a.file_name, a.size, a.duration_ms, a.local_file,
                a.file_key, a.file_nonce
            FROM attachments a JOIN messages m ON m.id = a.message_id
            WHERE a.role = '\(fileRole)' AND a.state = 'stored' AND a.view_once = 0 AND m.kind = 'text'
                AND m.timestamp >= ? AND a.local_file IS NOT NULL AND a.file_key IS NOT NULL
                AND a.file_nonce IS NOT NULL AND \(notDisappearing)
            ORDER BY m.timestamp, m.rowid, a.position
            """,
            arguments: [cutoff]
        ).map { row -> HistoryExportMedia in
            HistoryExportMedia(
                messageID: row["message_id"],
                position: row["position"],
                contentType: row["content_type"],
                fileName: row["file_name"],
                size: row["size"],
                durationMs: row["duration_ms"],
                localFile: AttachmentLocalFile(
                    fileID: row["local_file"],
                    key: row["file_key"],
                    nonce: row["file_nonce"]
                )
            )
        }
    }
}
