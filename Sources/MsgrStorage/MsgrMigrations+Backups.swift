import GRDB

extension MsgrMigrations {
    /// `v13_backups` (MSGR-9.3-IOS), appended after `v12_message_previews`: secure-backup setup's local state on
    /// the one preferences row. `backup_tier_intent` is the tier the user picked (`free` | `paid`; NULL = never
    /// set up), an intent only: paid activation is MSGR-9.5-IOS's. `backup_state` is what the Privacy row reports
    /// (`off` | `pendingFirstBackup` | `on`; `on` is set only by MSGR-9.4-IOS's first successful upload). Neither
    /// column can hold a key: the derived keys live in the Keychain and the recovery key is never stored.
    static func registerSecureBackups(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v13_backups") { db in
            try db.execute(sql: """
            ALTER TABLE preferences ADD COLUMN backup_tier_intent TEXT
                CHECK (backup_tier_intent IS NULL OR backup_tier_intent IN ('free', 'paid'));
            ALTER TABLE preferences ADD COLUMN backup_state TEXT NOT NULL DEFAULT 'off'
                CHECK (backup_state IN ('off', 'pendingFirstBackup', 'on'));
            """)
        }
    }
}
