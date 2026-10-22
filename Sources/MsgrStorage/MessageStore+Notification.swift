import Foundation
import GRDB

public extension MessageStore {
    /// Resolves an opaque local message id to its existing conversation for a notification tap. Read-only: a
    /// deleted or unknown message never creates a conversation, and no peer identity leaves the encrypted store.
    func notificationConversation(messageID: String) throws(MsgrStorageError) -> String? {
        try read { db in
            try String.fetchOne(
                db,
                sql: """
                SELECT c.id FROM messages m JOIN conversations c ON c.id = m.conversation_id
                WHERE m.id = ?
                """,
                arguments: [messageID]
            )
        }
    }

    /// The text a new-message notification may show for `messageID` (MSGR-4.10-IOS), read from the row this device
    /// already decrypted: the body of an INCOMING `text` row without attachments, trimmed of surrounding whitespace.
    /// Nil — the caller shows the generic "New message" — for anything without displayable text: a gone message, an
    /// attachment message (a `text` row with `attachments` children: photo, file, voice, view-once — its caption is
    /// never previewed), a system row (Unsupported, Undecryptable, dropped content, …), an outgoing row, or a blank
    /// body. Whether the text may be shown at all (the preference, the app lock) is the caller's decision; this only
    /// says what there is to show.
    func notificationPreview(messageID: String) throws(MsgrStorageError) -> String? {
        let body: String? = try read { db in
            try String.fetchOne(
                db,
                sql: """
                SELECT m.body FROM messages m
                WHERE m.id = ? AND m.kind = 'text' AND m.direction = 'incoming'
                    AND NOT EXISTS (SELECT 1 FROM attachments a WHERE a.message_id = m.id AND a.role = 'file')
                """,
                arguments: [messageID]
            )
        }
        guard let text = body?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
