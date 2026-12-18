import GRDB

extension MsgrMigrations {
    /// `v38_peer_screenshot_flag` (MSGR-33.7-IOS), appended AFTER every shipped migration (so after
    /// `v37_screenshot_lock`): `peer_profiles.screenshots_allowed`, the peer's published "allows screenshots" flag
    /// as the last fetch opened it. 1 only for a flags ciphertext that authenticated and opened to
    /// `screenshotsAllowed: true`; every other state (absent, unreadable, false, an undecryptable profile) is 0, so
    /// an upgraded row shows no dot until its next fetch. Written only by `PeerProfileStore.recordFetch` /
    /// `recordFetchWithoutProfile`.
    static func registerPeerScreenshotFlag(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v38_peer_screenshot_flag") { db in
            try db.execute(sql: "ALTER TABLE peer_profiles ADD COLUMN screenshots_allowed INTEGER NOT NULL DEFAULT 0")
        }
    }
}
