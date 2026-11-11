import GRDB

extension MsgrMigrations {
    /// `v20_nicknames` (MSGR-18.5-IOS): private contact nicknames, synced to this account's own devices.
    ///
    /// - `peer_profiles.nickname` is the nickname this account gave the peer (NULL: none, never ""), keyed by the
    ///   peer's aci like every other `peer_profiles` column, and `nickname_updated_at` the ms-epoch timestamp of the
    ///   last change — a set OR a removal — the per-peer order key of `nicknameSync` (strictly newer wins; equal or
    ///   older is ignored). A removal keeps the timestamp with a NULL nickname, so an older set cannot resurrect it.
    /// - `account_state_outbox` gains the `'nickname'` kind (its `target_author_aci` names the peer). SQLite cannot
    ///   ALTER a CHECK constraint, so the table is rebuilt with the widened CHECK and every row copied with its id; the
    ///   AUTOINCREMENT sequence follows the copied ids.
    ///
    /// Appended AFTER every shipped migration (forward-only), so after `v19_backup_last_success`.
    static func registerNicknames(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v20_nicknames") { db in
            try db.execute(sql: """
            ALTER TABLE peer_profiles ADD COLUMN nickname TEXT;
            ALTER TABLE peer_profiles ADD COLUMN nickname_updated_at INTEGER;
            CREATE TABLE account_state_outbox_v20 (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL CHECK (kind IN ('delete', 'folders', 'privacy', 'nickname')),
                target_timestamp INTEGER,
                target_author_aci TEXT,
                created_at INTEGER NOT NULL
            );
            INSERT INTO sqlite_sequence (name, seq)
            SELECT 'account_state_outbox_v20', seq FROM sqlite_sequence WHERE name = 'account_state_outbox';
            INSERT INTO account_state_outbox_v20 (id, kind, target_timestamp, target_author_aci, created_at)
            SELECT id, kind, target_timestamp, target_author_aci, created_at FROM account_state_outbox;
            DROP TABLE account_state_outbox;
            ALTER TABLE account_state_outbox_v20 RENAME TO account_state_outbox;
            """)
        }
    }
}
