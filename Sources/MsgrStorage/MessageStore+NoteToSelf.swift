import Foundation
import GRDB

/// The send path's one question about Note to Self (MSGR-4.23-IOS).
///
/// Note to Self is a `kind = 'noteToSelf'` conversation with no `recipient_aci`, so `recipientAci` (whose contract is
/// "the peer of a DIRECT conversation") rightly throws `.conversationNotFound` for it. The sender asks this first and
/// stores a Note to Self text locally instead of resolving a peer it does not have.
public extension MessageStore {
    /// Whether `conversationID` is the note-to-self conversation (by its stored kind, not its id). False for a
    /// conversation that does not exist.
    func isNoteToSelf(conversationID: String) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM conversations WHERE id = ? AND kind = 'noteToSelf')",
                arguments: [conversationID]
            ) ?? false
        }
    }
}
