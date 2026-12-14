import GRDB

extension MsgrMigrations {
    /// `v37_screenshot_lock` (MSGR-33.16-IOS), appended AFTER every shipped migration (so after
    /// `v36_screenshot_policy`): the lock-feedback state of a 1:1 chat. Both tables are written only by
    /// `MessageStore+ScreenshotLock`.
    ///
    /// - `screenshot_lock_reports`: the newest `screenshotLock` received from each PEER DEVICE of a chat (`locked` and
    ///   the document's timestamp). A chat shows the "can't read this chat" banner while any row of it is locked.
    /// - `screenshot_lock_sent`: the last lock state THIS device sent for a chat, with its timestamp. A chat with no
    ///   row counts as last sent "not locked", so the first evaluation after install reports only a locked chat.
    ///
    /// Both cascade with their conversation. Additive: every existing chat has no rows.
    static func registerScreenshotLock(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v37_screenshot_lock") { db in
            try db.execute(
                sql: """
                CREATE TABLE screenshot_lock_reports (
                    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    device_id INTEGER NOT NULL,
                    locked INTEGER NOT NULL,
                    timestamp INTEGER NOT NULL,
                    PRIMARY KEY (conversation_id, device_id)
                )
                """
            )
            try db.execute(
                sql: """
                CREATE TABLE screenshot_lock_sent (
                    conversation_id TEXT PRIMARY KEY REFERENCES conversations(id) ON DELETE CASCADE,
                    locked INTEGER NOT NULL,
                    timestamp INTEGER NOT NULL
                )
                """
            )
        }
    }
}
