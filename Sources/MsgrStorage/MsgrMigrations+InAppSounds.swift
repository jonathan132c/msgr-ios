import GRDB

extension MsgrMigrations {
    /// `v21_in_app_sounds` (MSGR-20.5-IOS), appended AFTER every shipped migration (registration order, so after
    /// MSGR-18.5-IOS's `v20_nicknames`): `preferences.in_app_sounds`, the Privacy screen's "In-app sounds" switch —
    /// whether the in-app message cues (`message_incoming` / `message_outgoing`) play while the app is open. On (1) by
    /// default, so a fresh install and an upgraded device both start with the cues on. Read and written only by
    /// `PreferencesStore.readInAppSounds` / `writeInAppSounds`, never by `write` (as with "Show message text").
    static func registerInAppSounds(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v21_in_app_sounds") { db in
            try db.execute(sql: "ALTER TABLE preferences ADD COLUMN in_app_sounds INTEGER NOT NULL DEFAULT 1")
        }
    }
}
