import Foundation
import GRDB

/// A conversation's chat background photo (MSGR-29.2-IOS, `conversations.chat_background`, v26). The bytes live inside
/// the SQLCipher database — encrypted at rest, per conversation, kept across launches — and arrive already
/// metadata-stripped by the shell. Local only: nothing here reaches the relay or another device, and nothing logs.
public extension MessageStore {
    /// Sets `conversationID`'s background to `imageData`, or restores the default background when it is nil. The live
    /// conversation observation re-emits with the new `ConversationSnapshot.chatBackground`. Throws
    /// `.conversationNotFound` for an unknown id.
    func setChatBackground(_ imageData: Data?, conversationID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE conversations SET chat_background = ? WHERE id = ?",
                arguments: [imageData, conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.conversationNotFound }
        }
    }

    /// `conversationID`'s background photo, or nil for the default background. Throws `.conversationNotFound` for an
    /// unknown id.
    func chatBackground(conversationID: String) throws(MsgrStorageError) -> Data? {
        let row = try read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT chat_background FROM conversations WHERE id = ?",
                arguments: [conversationID]
            )
        }
        guard let row else { throw .conversationNotFound }
        return row["chat_background"]
    }
}
