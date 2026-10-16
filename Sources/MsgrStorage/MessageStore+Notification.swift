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
}
