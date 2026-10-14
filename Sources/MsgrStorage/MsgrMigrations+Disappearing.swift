import GRDB

extension MsgrMigrations {
    /// `v9_disappearing` (MSGR-5.3-IOS): disappearing messages. `messages.expires_at` (v2, ms-epoch) and
    /// `conversations.timer_seconds` (v2) already exist. `expire_timer_seconds` is the SENDER's timer the message
    /// carried, so an incoming message's countdown starts from it at read time even if this device's setting lags;
    /// NULL = no timer. `exclude_from_backup` = 1 marks a message whose conversation timer was under 1 day when it was
    /// inserted (MSGR-9.3-IOS honours it). `preferences.default_timer_seconds` is the timer a new conversation starts
    /// with (0 = Off). `messages_expires_at` serves the expiry job's MIN / range reads. Plain ADD COLUMNs: no CHECK
    /// changes, so no table rebuild.
    static func registerDisappearing(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v9_disappearing") { db in
            try db.execute(sql: """
            ALTER TABLE messages ADD COLUMN expire_timer_seconds INTEGER;
            ALTER TABLE messages ADD COLUMN exclude_from_backup INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE preferences ADD COLUMN default_timer_seconds INTEGER NOT NULL DEFAULT 0;
            CREATE INDEX messages_expires_at ON messages(expires_at) WHERE expires_at IS NOT NULL;
            """)
        }
    }
}
