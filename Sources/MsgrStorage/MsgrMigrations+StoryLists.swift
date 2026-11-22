import GRDB

extension MsgrMigrations {
    /// `v23_story_lists` (MSGR-23.16-IOS), appended AFTER every shipped migration (so after `v22_story_replies`): the
    /// story composer's custom lists, a local-only stored format (`StoryListStore`; contracts/msgr-23-16-ios.yaml).
    ///
    /// - `story_lists`: one row per list — its random id, the trimmed non-blank name and its ms-epoch creation time.
    /// - `story_list_members`: the list's people as lowercased acis, each at most once per list, deleted with the list.
    ///
    /// Nothing here is synced or sent: a list story leaves as ordinary 1:1 story envelopes to the members that are
    /// still accepted and unblocked at post time (`MessageStore.storyAudience(limitedTo:excludingAci:)`).
    static func registerStoryLists(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v23_story_lists") { db in
            try db.execute(sql: """
            CREATE TABLE story_lists (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL CHECK (length(trim(name)) > 0),
                created_at INTEGER NOT NULL
            );
            CREATE TABLE story_list_members (
                list_id TEXT NOT NULL REFERENCES story_lists(id) ON DELETE CASCADE,
                aci TEXT NOT NULL,
                PRIMARY KEY (list_id, aci)
            );
            """)
        }
    }
}
