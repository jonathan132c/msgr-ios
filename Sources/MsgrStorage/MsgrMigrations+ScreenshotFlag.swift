import GRDB

extension MsgrMigrations {
    /// `v34_peer_screenshot_flag` (MSGR-33.7-IOS), appended AFTER every shipped migration (so after
    /// `v36_screenshot_policy`): adds `peer_profiles.screenshots_allowed INTEGER NOT NULL DEFAULT 0` — whether the
    /// peer's primary device published a sealed flag that opened to exactly `screenshotsAllowed: true`. Additive: no
    /// table is rebuilt, and every existing row reads 0 ("no dot") until a profile fetch opens a `true`. Written only
    /// by `PeerProfileStore`'s `recordFetch` (the value) and `recordFetchWithoutProfile` (cleared); never synced, sent
    /// or backed up as a setting.
    static func registerScreenshotFlag(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v34_peer_screenshot_flag") { db in
            try db.execute(sql: "ALTER TABLE peer_profiles ADD COLUMN screenshots_allowed INTEGER NOT NULL DEFAULT 0")
        }
    }
}
