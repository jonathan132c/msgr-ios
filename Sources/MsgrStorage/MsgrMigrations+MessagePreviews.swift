import GRDB

extension MsgrMigrations {
    /// `v12_message_previews` (MSGR-4.10-IOS): "Show message text" for new-message notifications, a column of the one
    /// `preferences` row. Appended AFTER every shipped migration (forward-only). An existing row gets the default, ON —
    /// the opt-out the Notifications screen offers; a reader that cannot read it treats it as OFF.
    /// MSGR-4.33-IOS: this `DEFAULT 1` (over v7's seeded row) IS the setting's registered default — a never-set store
    /// reads ON, and since an applied migration never runs again it never overwrites an explicit choice. Pinned by
    /// NotificationPreviewDefaultTests and PreferencesStoreTests; no UserDefaults registration exists for it.
    static func registerMessagePreviews(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v12_message_previews") { db in
            try db.execute(sql: "ALTER TABLE preferences ADD COLUMN message_previews INTEGER NOT NULL DEFAULT 1")
        }
    }
}
