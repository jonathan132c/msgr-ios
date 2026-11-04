import GRDB

extension MsgrMigrations {
    /// `v16_account_state` (MSGR-7.5-IOS, docs/linked-account-state.md): the linked-device account-state sync's two
    /// tables. `account_state_versions` holds, per state key (`reaction:<message id>`, `pin:<message id>`,
    /// `timer:<conversation id>`, `block:<aci>`, `folders`, `privacy`), the winning change's sender timestamp and
    /// canonical value — the last-writer-wins rule's memory, so an older or replayed change never undoes a newer one.
    /// A message's `reaction:` / `pin:` rows are pruned in the transaction that deletes it
    /// (`AccountStateVersions.prune`, MSGR-11.73-IOS — code only, this shipped SQL is unchanged); a `timer:` row lives
    /// as long as its conversation, which is never deleted.
    /// `account_state_outbox` queues what this device owes the account's other devices from writes that never pass
    /// through `MessageSender`: an account-scoped message deletion (Delete for me, queued in the deleting transaction,
    /// by target author + timestamp) and a changed folder list or privacy toggle (queued when `AccountStateStore`
    /// detects it; the content is read from the version row at send time). A row goes only after the publisher sent it
    /// (or the account has no other device), so a sync survives a crash or an offline spell. Neither table holds a
    /// body, a key or a credential.
    /// Appended AFTER every shipped migration (forward-only).
    static func registerAccountState(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v16_account_state") { db in
            try db.execute(sql: """
            CREATE TABLE account_state_versions (
                key TEXT PRIMARY KEY NOT NULL,
                timestamp INTEGER NOT NULL,
                value TEXT NOT NULL
            );
            CREATE TABLE account_state_outbox (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL CHECK (kind IN ('delete', 'folders', 'privacy')),
                target_timestamp INTEGER,
                target_author_aci TEXT,
                created_at INTEGER NOT NULL
            );
            """)
        }
    }
}
