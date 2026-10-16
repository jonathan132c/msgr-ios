import GRDB

extension MsgrMigrations {
    static func registerFeatureMigrations(_ migrator: inout DatabaseMigrator) {
        registerDisappearing(&migrator)
        registerAttachments(in: &migrator)
        registerGroups(&migrator)
        registerV9(&migrator)
        registerV10(&migrator)
    }

    static func registerV10(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v10_discoverability_intent") { db in
            // Everyone/unsynced was also the old installation default: it proves no explicit user intent.
            // Preserve the remote account's choice until this device chooses. Nobody is unambiguous and must be
            // re-sent once, even if marked synced: an older overlapping PUT could have left the server enabled.
            try db.execute(sql: """
            ALTER TABLE preferences ADD COLUMN discoverability_chosen INTEGER NOT NULL DEFAULT 0
                CHECK (discoverability_chosen IN (0, 1));
            UPDATE preferences SET discoverability_chosen = 1
                WHERE find_by_number = 'nobody' OR discoverability_synced = 1;
            UPDATE preferences SET discoverability_synced = 0 WHERE find_by_number = 'nobody';
            """)
        }
    }
}
