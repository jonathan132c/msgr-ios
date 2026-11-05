import GRDB

extension MsgrMigrations {
    /// `v19_muted` (MSGR-18.2-IOS): `conversations.muted`, the contact profile's Mute notifications flag. A local,
    /// per-device choice: it is written only by `MessageStore.setMuted`, never sent to the relay or another device.
    /// Additive: every existing conversation reads 0 (not muted). Appended AFTER every shipped migration
    /// (forward-only).
    static func registerMuted(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v19_muted") { db in
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN muted INTEGER NOT NULL DEFAULT 0")
        }
    }
}
