import Foundation
import GRDB

/// MSGR-4.21-IOS: which stored messages the Notification Service Extension already announced in a rewritten
/// notification (`v18_extension_notified`), so the app — draining the same mailbox when it next runs — never posts a
/// duplicate banner for one of them. Only the random local message id is kept; nothing here logs.
public extension MessageStore {
    /// Records `messageIDs` as already notified by the extension, in one transaction (an id already recorded stays).
    func markExtensionNotified(messageIDs: [String]) throws(MsgrStorageError) {
        guard !messageIDs.isEmpty else { return }
        try write { db in
            for id in messageIDs {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO extension_notified (message_id) VALUES (?)",
                    arguments: [id.lowercased()]
                )
            }
        }
    }

    /// Whether the extension already announced `messageID`.
    func wasExtensionNotified(messageID: String) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM extension_notified WHERE message_id = ?)",
                arguments: [messageID.lowercased()]
            ) ?? false
        }
    }

    /// Re-runs every live observation of this store's database: the extension (another process) may have stored
    /// messages since (`MsgrDatabase.notifyExternalChanges`).
    func notifyExternalChanges() throws(MsgrStorageError) {
        try database.notifyExternalChanges()
    }
}
