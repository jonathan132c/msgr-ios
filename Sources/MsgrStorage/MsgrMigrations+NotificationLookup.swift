import GRDB

extension MsgrMigrations {
    /// MSGR-4.27-IOS: the extension's app-first fallback searches only recently processed envelopes. Appended after
    /// every shipped migration; the covering index supports the time bound and newest-first traversal on upgrades.
    static func registerNotificationLookup(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v21_notification_lookup") { db in
            try db.execute(sql: """
            CREATE INDEX processed_envelopes_processed_at ON processed_envelopes(processed_at DESC, guid)
            """)
        }
    }
}
