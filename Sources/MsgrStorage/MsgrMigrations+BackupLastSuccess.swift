import GRDB

extension MsgrMigrations {
    /// `v19_backup_last_success` (MSGR-9.4-IOS), appended AFTER every shipped migration (registration order, so after
    /// MSGR-18.2-IOS's `v19_muted`): `preferences.backup_last_success_at`, the ms-epoch time the last secure backup
    /// finished uploading. NULL until a first upload succeeds; written only by `PreferencesStore.recordBackupSuccess`,
    /// in the same statement that moves `backup_state` to 'on', and only after the object store answered 2xx.
    static func registerBackupLastSuccess(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v19_backup_last_success") { db in
            try db.execute(sql: "ALTER TABLE preferences ADD COLUMN backup_last_success_at INTEGER")
        }
    }
}
