import GRDB

extension MsgrMigrations {
    /// `v15_folder_index` (MSGR-11.50-IOS): an index on `conversations(folder, request_state)`, so each folder's count
    /// (`ConversationStore.folderColumnsSQL`'s correlated `count(*)` over the accepted conversations filed under it,
    /// read by every chat-list snapshot, rename and restore) is an index search instead of a scan of every
    /// conversation per folder. Index only: no table, column or row changes, so the count's SQL and its result are
    /// exactly what they were. Appended AFTER every shipped migration (forward-only).
    static func registerFolderIndex(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v15_folder_index") { db in
            try db.execute(sql: "CREATE INDEX conversations_folder_count ON conversations(folder, request_state)")
        }
    }
}
