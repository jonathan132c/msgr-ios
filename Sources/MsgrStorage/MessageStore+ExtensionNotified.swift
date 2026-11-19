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

    /// MSGR-11.86-IOS: deletes, in one write, every marker whose message is no longer stored (expired, deleted for me,
    /// reported, or never stored here), so `extension_notified` — which has no timestamp to age rows by — never grows
    /// past the messages it describes. A marker of a stored message is kept, compared case-insensitively as it is
    /// written. The app calls this before its first drain, after the launch expiry purge. The extension marks only
    /// after its message's transaction committed, so a concurrent marker for a stored message is safe: the delete
    /// sees committed message rows in one write transaction of the WAL database the extension shares.
    func pruneExtensionNotified() throws(MsgrStorageError) {
        try write { db in
            try db.execute(
                sql: """
                DELETE FROM extension_notified
                WHERE message_id NOT IN (SELECT lower(id) FROM messages WHERE id IS NOT NULL)
                """
            )
        }
    }

    /// Re-runs every live observation of this store's database: the extension (another process) may have stored
    /// messages since (`MsgrDatabase.notifyExternalChanges`).
    func notifyExternalChanges() throws(MsgrStorageError) {
        try database.notifyExternalChanges()
    }
}
