import GRDB

extension MsgrMigrations {
    /// `v36_screenshot_policy` (MSGR-33.10-IOS), appended AFTER every shipped migration (so after
    /// `v35_direct_disbands`): the screenshot requirement of a chat, per direction, plus the group's flag.
    ///
    /// - `conversations.own_screenshot_requirement` / `_at`: this account's requirement of the peer of a 1:1 chat, and
    ///   the ms-epoch timestamp of the document that set it. Written only by `MessageStore.setOwnScreenshotRequirement`
    ///   (this device's toggle) and `applyOwnScreenshotPolicySync` (another own device's `sentSync`).
    /// - `conversations.peer_screenshot_requirement` / `_at`: the peer's requirement of this device, with its
    ///   timestamp. Written only by `MessageStore.applyScreenshotPolicy` and the text re-learn
    ///   (`raisePeerScreenshotRequirement`).
    /// - `groups.block_screenshotters`: the admin's flag, as the relay returns it. Written only by `GroupStore`.
    ///
    /// Additive: every existing conversation and group reads 0 (no requirement) with no timestamp.
    static func registerScreenshotPolicy(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v36_screenshot_policy") { db in
            let columns = [
                "conversations ADD COLUMN own_screenshot_requirement INTEGER NOT NULL DEFAULT 0",
                "conversations ADD COLUMN own_screenshot_requirement_at INTEGER",
                "conversations ADD COLUMN peer_screenshot_requirement INTEGER NOT NULL DEFAULT 0",
                "conversations ADD COLUMN peer_screenshot_requirement_at INTEGER",
                "groups ADD COLUMN block_screenshotters INTEGER NOT NULL DEFAULT 0",
            ]
            for column in columns {
                try db.execute(sql: "ALTER TABLE \(column)")
            }
        }
    }
}
