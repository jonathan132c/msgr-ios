import GRDB

extension MsgrMigrations {
    /// Appended after v20_nicknames. Paid intent alone never establishes a confirmed provider.
    static func registerBackupPaidMedia(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v21_backup_paid_media") { db in
            try db.execute(sql: """
            ALTER TABLE preferences ADD COLUMN backup_active_tier TEXT
                CHECK (backup_active_tier IN ('free', 'paid'));
            UPDATE preferences SET backup_active_tier = 'free'
                WHERE backup_state != 'off' AND backup_tier_intent = 'free';
            CREATE TABLE backup_media_uploads (
                backup_id BLOB NOT NULL CHECK (length(backup_id) = 16),
                attachment_id TEXT NOT NULL,
                nonce BLOB NOT NULL CHECK (length(nonce) = 12),
                digest BLOB NOT NULL CHECK (length(digest) = 32),
                sealed_length INTEGER NOT NULL CHECK (sealed_length >= 28),
                plaintext_length INTEGER NOT NULL CHECK (plaintext_length >= 0),
                completed_at INTEGER NOT NULL,
                PRIMARY KEY (backup_id, attachment_id)
            );
            """)
        }
    }
}
