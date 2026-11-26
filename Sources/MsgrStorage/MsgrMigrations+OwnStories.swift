import GRDB

extension MsgrMigrations {
    /// `v24_own_stories` (MSGR-23.17-IOS), appended AFTER every shipped migration (so after
    /// `v21_notification_lookup`): this account's OWN posted stories, so the Stories tab's My story card can show the
    /// latest one and play them back. The received-story `stories` table stays received-only.
    ///
    /// - `own_stories`: one row per successful post — a random id, the kind (`text` / `photo` / `video`), the text
    ///   story's body / background / font / link or the media story's caption, an optional small photo `preview`
    ///   (a downscaled, re-encoded JPEG with no metadata — never the posted file), the ms-epoch post time and its
    ///   expiry (`timestamp + StoryRules.lifetimeMilliseconds`).
    ///
    /// Local only: written ONLY by `StoryStore.recordOwnPost` after a send succeeded, deleted by the expiry sweep
    /// (`StoryStore.deleteExpired`) and by turning Stories off (`StoryStore.clear`); never synced, sent or backed up.
    static func registerOwnStories(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v24_own_stories") { db in
            try db.execute(sql: """
            CREATE TABLE own_stories (
                id TEXT PRIMARY KEY NOT NULL,
                kind TEXT NOT NULL CHECK (kind IN ('text', 'photo', 'video')),
                body TEXT,
                background TEXT,
                font TEXT,
                caption TEXT,
                link_url TEXT,
                preview BLOB,
                timestamp INTEGER NOT NULL,
                expires_at INTEGER NOT NULL
            );
            """)
        }
    }
}
