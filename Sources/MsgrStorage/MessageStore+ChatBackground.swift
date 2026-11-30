import Foundation
import GRDB

/// A conversation's chat background photo (MSGR-29.2-IOS, `chat_background_photos`, v29). The bytes live inside
/// the SQLCipher database — encrypted at rest, per conversation, kept across launches — and arrive already
/// metadata-stripped by the shell. Local only: nothing here reaches the relay or another device, and nothing logs.
public extension MessageStore {
    /// Sets `conversationID`'s background to `imageData`, or restores the default background when it is nil. The live
    /// conversation observation re-emits with the new `ConversationSnapshot.chatBackground`. Throws
    /// `.conversationNotFound` for an unknown id.
    func setChatBackground(_ imageData: Data?, conversationID: String) throws(MsgrStorageError) {
        let revision = imageData.map { _ in UUID().uuidString }
        try write { db in
            try db.execute(
                sql: "UPDATE conversations SET chat_background_revision = ? WHERE id = ?",
                arguments: [revision, conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.conversationNotFound }
            if let imageData {
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO chat_background_photos (conversation_id, chat_background) VALUES (?, ?)
                    """,
                    arguments: [conversationID, imageData]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM chat_background_photos WHERE conversation_id = ?",
                    arguments: [conversationID]
                )
            }
        }
    }

    /// `conversationID`'s background photo, or nil for the default background. Throws `.conversationNotFound` for an
    /// unknown id.
    func chatBackground(conversationID: String) throws(MsgrStorageError) -> Data? {
        let row = try read { db in
            try Row.fetchOne(
                db,
                sql: """
                SELECT p.chat_background FROM conversations c
                LEFT JOIN chat_background_photos p ON p.conversation_id = c.id WHERE c.id = ?
                """,
                arguments: [conversationID]
            )
        }
        guard let row else { throw .conversationNotFound }
        return row["chat_background"]
    }
}

/// Keeps only the current photo for one conversation observation. The revision and bytes are read in the same
/// database snapshot, and the revision changes even when a replacement has the same byte length.
final class ChatBackgroundSnapshotCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entry: (revision: String, photo: Data?)?

    func resolve(_ db: Database, _ conversationID: String, revision: String?) throws -> Data? {
        try lock.withLock {
            guard let revision else {
                entry = nil
                return nil
            }
            if let entry, entry.revision == revision {
                return entry.photo
            }
            let photo = try Data.fetchOne(
                db,
                sql: "SELECT chat_background FROM chat_background_photos WHERE conversation_id = ?",
                arguments: [conversationID]
            )
            entry = (revision, photo)
            return photo
        }
    }
}
