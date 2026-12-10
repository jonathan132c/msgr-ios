import Foundation
import GRDB

extension MessageStore {
    /// `fetchSnapshot`'s message rows: the newest `LIMIT ?` messages of conversation `?`, oldest first (timestamp, then
    /// insertion order), each quote author resolved to `peer` / `me` / `unknown` (see `fetchSnapshot`) and a group
    /// text's sender-name sources (`groupSenderNameSQL`, MSGR-6.3-IOS / MSGR-6.10-IOS).
    static let snapshotRowsSQL = """
    SELECT * FROM (
        SELECT m.id, m.direction, m.kind, m.system_type, m.timestamp, m.body, m.status, m.quote_timestamp,
            m.quote_text, m.edited_at, m.expires_at, m.rowid AS row_order,
            m.story_kind, m.story_excerpt, m.story_expires_at,
            \(groupSenderNameSQL),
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
        \(groupSenderProfileJoinSQL)
        WHERE m.conversation_id = ?
        ORDER BY m.timestamp DESC, m.rowid DESC
        LIMIT ?
    )
    ORDER BY timestamp, row_order
    """

    /// One `ConversationMessage` from a `fetchSnapshot` row with its reactions (MSGR-5.7-IOS) and its files
    /// (MSGR-5.5-IOS); the quote author arrives resolved to me / peer / unknown, never an aci. Kept apart from
    /// `MessageStore+SQL` so that file stays within the length limit.
    static func snapshotMessage(
        from row: Row,
        reactions: [MessageReaction],
        attachments: [AttachmentDescriptor],
        linkPreview: LinkPreviewDescriptor? = nil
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
            editedAt: row["edited_at"],
            reactions: reactions,
            senderName: groupSenderName(row),
            attachments: attachments,
            linkPreview: linkPreview,
            story: storyPreview(row),
            expiresAt: row["expires_at"]
        )
    }
}
