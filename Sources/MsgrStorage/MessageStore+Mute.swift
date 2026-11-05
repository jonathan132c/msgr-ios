import Foundation
import GRDB

/// The contact profile's Mute notifications flag (MSGR-18.2-IOS, `conversations.muted`, v19). Local only: nothing
/// here reaches the relay or another device, and nothing logs.
public extension MessageStore {
    /// Sets or clears `conversationID`'s muted flag. The live conversation observation re-emits with the new
    /// `ConversationSnapshot.isMuted`. Throws `.conversationNotFound` for an unknown id.
    func setMuted(_ muted: Bool, conversationID: String) throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: "UPDATE conversations SET muted = ? WHERE id = ?",
                arguments: [muted, conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.conversationNotFound }
        }
    }

    /// Whether `conversationID` is muted. Throws `.conversationNotFound` for an unknown id.
    func isMuted(conversationID: String) throws(MsgrStorageError) -> Bool {
        let muted = try read { db in
            try Bool.fetchOne(db, sql: "SELECT muted FROM conversations WHERE id = ?", arguments: [conversationID])
        }
        guard let muted else { throw .conversationNotFound }
        return muted
    }
}
