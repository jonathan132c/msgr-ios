import GRDB

extension MsgrMigrations {
    /// `v30_pending_shares` (MSGR-28.4-IOS), appended AFTER every shipped migration (so after
    /// `v29_chat_background_photos`): the share extension's hand-off to the app. One row is one piece of shared content
    /// waiting for the app to place it into `conversation_id`'s composer — a text or a URL (`body`), or an image whose
    /// bytes are sealed in the encrypted attachment store under `local_file`, with its per-file `local_key` /
    /// `local_nonce` (the v9 `attachments` row shape); `position` keeps one share's items in the order they were
    /// shared. The key material exists only here, inside the SQLCipher
    /// database, never beside the file. Rows are written only by `PendingShareStore.insert` and removed once the app
    /// placed them; deleting a conversation drops its pending shares (the sealed file is then an orphan the shell's
    /// sweep removes).
    static func registerPendingShares(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v30_pending_shares") { db in
            try db.execute(sql: """
            CREATE TABLE pending_shares (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                kind TEXT NOT NULL CHECK (kind IN ('text', 'url', 'image')),
                body TEXT,
                content_type TEXT,
                byte_count INTEGER,
                local_file TEXT,
                local_key BLOB,
                local_nonce BLOB,
                created_at INTEGER NOT NULL,
                position INTEGER NOT NULL,
                CHECK (
                    (kind = 'image' AND body IS NULL AND content_type IS NOT NULL AND byte_count IS NOT NULL
                        AND local_file IS NOT NULL AND local_key IS NOT NULL AND local_nonce IS NOT NULL)
                    OR (kind != 'image' AND body IS NOT NULL AND local_file IS NULL AND local_key IS NULL
                        AND local_nonce IS NULL)
                )
            );
            CREATE INDEX pending_shares_order ON pending_shares(created_at, position, id);
            """)
        }
    }
}
