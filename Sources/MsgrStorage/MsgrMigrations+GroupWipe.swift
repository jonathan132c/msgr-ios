import GRDB

extension MsgrMigrations {
    /// `v33_group_wipe` (MSGR-33.15-IOS), appended AFTER every shipped migration (so after `v32_group_avatar`):
    /// - `wiped_groups`: one row per group this device wiped (a confirmed disband, or a 404 from a group route), so a
    ///   later group-tagged envelope — or a 1:1 `groupKey` / `senderKeyDistribution` naming it — is acked and dropped
    ///   instead of recreating the group as a placeholder. No FK: the group row it names is gone.
    /// - `group_disband_pending`: a received `groupDisband` whose `GET /groups/{id}` has not answered yet. Recorded in
    ///   the envelope's own transaction (the ratchet already advanced, so the document can never be decrypted again),
    ///   cleared by a 200 / 403 / 404 answer, kept across a network error and retried on the next connect.
    /// Written only by `MessageStore+GroupWipe`.
    static func registerGroupWipe(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v33_group_wipe") { db in
            try db.execute(sql: """
            CREATE TABLE wiped_groups (
                group_id TEXT PRIMARY KEY NOT NULL,
                wiped_at INTEGER NOT NULL
            );
            CREATE TABLE group_disband_pending (
                group_id TEXT PRIMARY KEY NOT NULL,
                received_at INTEGER NOT NULL
            );
            """)
        }
    }
}
