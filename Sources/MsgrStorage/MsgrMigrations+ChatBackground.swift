import GRDB

extension MsgrMigrations {
    /// `v26_chat_background` (MSGR-29.2-IOS), appended AFTER every shipped migration (so after
    /// `v25_reaction_notifications`): `conversations.chat_background`, the photo the user chose as that conversation's
    /// background — already metadata-stripped and downscaled by the shell — kept inside the SQLCipher database so it is
    /// encrypted at rest like every other column. Nullable: NULL is the default background, which every existing
    /// conversation keeps. `v27_chat_background_revision` lets live snapshots skip re-reading unchanged photos.
    static func registerChatBackground(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v26_chat_background") { db in
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN chat_background BLOB")
        }
        migrator.registerMigration("v27_chat_background_revision") { db in
            // An earlier build added this column in v26. Keep its revisions if present.
            let columns = try db.columns(in: "conversations")
            if !columns.contains(where: { $0.name == "chat_background_revision" }) {
                try db.execute(sql: "ALTER TABLE conversations ADD COLUMN chat_background_revision TEXT")
            }
            try db.execute(sql: """
            UPDATE conversations
            SET chat_background_revision = lower(hex(randomblob(16)))
            WHERE chat_background IS NOT NULL AND chat_background_revision IS NULL
            """)
        }
        migrator.registerMigration("v28_chat_background_index") { db in
            try db.execute(sql: """
            CREATE INDEX chat_background_revisions ON conversations(id, chat_background_revision)
            WHERE chat_background_revision IS NOT NULL
            """)
        }
        migrator.registerMigration("v29_chat_background_photos") { db in
            try db.execute(sql: """
            CREATE TABLE chat_background_photos (
                conversation_id TEXT PRIMARY KEY NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                chat_background BLOB NOT NULL
            );
            INSERT INTO chat_background_photos (conversation_id, chat_background)
                SELECT id, chat_background FROM conversations WHERE chat_background IS NOT NULL;
            UPDATE conversations SET chat_background = NULL WHERE chat_background IS NOT NULL;
            """)
        }
    }
}
