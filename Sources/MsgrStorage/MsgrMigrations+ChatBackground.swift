import GRDB

extension MsgrMigrations {
    /// `v26_chat_background` (MSGR-29.2-IOS), appended AFTER every shipped migration (so after
    /// `v25_reaction_notifications`): `conversations.chat_background`, the photo the user chose as that conversation's
    /// background — already metadata-stripped and downscaled by the shell — kept inside the SQLCipher database so it is
    /// encrypted at rest like every other column. Nullable: NULL is the default background, which every existing
    /// conversation keeps. Written only by `MessageStore.setChatBackground`; local only — never synced, sent, exported
    /// or backed up.
    static func registerChatBackground(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v26_chat_background") { db in
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN chat_background BLOB")
        }
    }
}
