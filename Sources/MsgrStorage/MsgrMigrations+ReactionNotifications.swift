import GRDB

extension MsgrMigrations {
    /// `v25_reaction_notifications` (MSGR-19.5-IOS), appended AFTER every shipped migration (so after
    /// `v24_own_stories`): the peer reactions to this account's own messages that a notification owes, so the app and
    /// the Notification Service Extension — whichever did not store the reaction — announce each one exactly once.
    ///
    /// - `reaction_notifications`: one row per owed reaction, named like `ReactionNotice` (the target's local message
    ///   id, the reactor's aci, the reactor's reaction timestamp), this device's receipt time (`received_at`, what the
    ///   extension's bounded lookup reads) and whether a surface announced it. Its own table, not a `reactions` column,
    ///   so a later `reactions` rebuild never has to carry it; it cascades with its message.
    ///
    /// Written ONLY by `MessageStore.applyReaction` (insert) and `markReactionNotified`; pruned at launch by
    /// `pruneReactionNotifications`. Local only: never synced, sent or backed up.
    static func registerReactionNotifications(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v25_reaction_notifications") { db in
            try db.execute(sql: """
            CREATE TABLE reaction_notifications (
                message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                sender_aci TEXT NOT NULL,
                reacted_at INTEGER NOT NULL,
                received_at INTEGER NOT NULL,
                notified INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (message_id, sender_aci, reacted_at)
            );
            CREATE INDEX reaction_notifications_received ON reaction_notifications(received_at);
            """)
        }
    }
}
