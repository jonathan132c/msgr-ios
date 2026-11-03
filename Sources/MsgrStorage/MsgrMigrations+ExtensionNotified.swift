import GRDB

extension MsgrMigrations {
    /// `v18_extension_notified` (MSGR-4.21-IOS): the ids of messages the Notification Service Extension already showed
    /// in a rewritten notification, so the app never posts a second banner for them. Its own table (not a `messages`
    /// column, so the later `messages` rebuilds never have to carry it) holding only the random local message id — no
    /// content, no peer. Additive; appended AFTER every shipped migration (forward-only).
    static func registerExtensionNotified(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v18_extension_notified") { db in
            try db.execute(sql: "CREATE TABLE extension_notified (message_id TEXT PRIMARY KEY NOT NULL)")
        }
    }
}
