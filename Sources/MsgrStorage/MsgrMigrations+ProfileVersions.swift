import GRDB

extension MsgrMigrations {
    /// `v16_profile_versions` (MSGR-2.15-IOS): `peer_profiles.profile_version`, the server's opaque `updatedAt` token
    /// of the last fetched profile. It is compared for equality only (never parsed or ordered as a time), so a fetch
    /// whose token is unchanged keeps the stored avatar instead of downloading it again, and a changed token always
    /// re-downloads. NULL for every existing row (never fetched with a token), so the first fetch after the upgrade
    /// downloads as before. Column only: no existing row or value changes. Appended AFTER every shipped migration
    /// (so after v15_folder_index; forward-only).
    static func registerProfileVersions(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v16_profile_versions") { db in
            try db.execute(sql: "ALTER TABLE peer_profiles ADD COLUMN profile_version TEXT")
        }
    }
}
