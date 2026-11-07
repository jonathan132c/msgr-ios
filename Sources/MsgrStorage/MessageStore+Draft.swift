import Foundation
import GRDB

/// The conversation screen's unsent composer text (MSGR-4.26-IOS), kept in the existing `conversations.draft` column
/// (the chat row already previews it as "Draft: …"). Keyed by the conversation's own row, so one chat's draft can never
/// be read back for another. Local only: the draft stays inside the SQLCipher database, never reaches the relay,
/// another device, a backup or a log (account-state sync, the linked-device snapshot and the backup archive all leave
/// drafts out).
public extension MessageStore {
    /// Stores `draft` as `conversationID`'s unsent text; nil, empty or whitespace-only clears it (NULL). Throws
    /// `.conversationNotFound` for an unknown id.
    func setDraft(_ draft: String?, conversationID: String) throws(MsgrStorageError) {
        let stored = draft.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        try write { db in
            try db.execute(
                sql: "UPDATE conversations SET draft = ? WHERE id = ?",
                arguments: [stored, conversationID]
            )
            guard db.changesCount == 1 else { throw MsgrStorageError.conversationNotFound }
        }
    }

    /// `conversationID`'s stored unsent text, exactly as it was left, or nil when none is stored. Throws
    /// `.conversationNotFound` for an unknown id.
    func draft(conversationID: String) throws(MsgrStorageError) -> String? {
        let row = try read { db in
            try Row.fetchOne(db, sql: "SELECT draft FROM conversations WHERE id = ?", arguments: [conversationID])
        }
        guard let row else { throw .conversationNotFound }
        return row["draft"]
    }
}
