import GRDB

extension MsgrMigrations {
    /// `v32_group_avatar` (MSGR-6.16-IOS), appended AFTER every shipped migration (so after
    /// `v31_pending_shares_conversation`): the group's decrypted photo. `groups.avatar` is the JPEG opened from the
    /// `avatarAttachmentId` blob (docs/content-schema.md "Group state"), NULL while the group has none or it has not
    /// been opened yet; `groups.avatar_loaded_id` is the attachment id those bytes came from — an equality token like
    /// `peer_profiles.profile_version`, so an unchanged id costs no download and a changed one replaces the photo.
    /// Written only by `GroupStore.setAvatar` / `clearAvatar`; `GroupStore.save` never touches either column, so a
    /// rename or any other re-save keeps the photo.
    static func registerGroupAvatar(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v32_group_avatar") { db in
            try db.execute(sql: """
            ALTER TABLE groups ADD COLUMN avatar BLOB;
            ALTER TABLE groups ADD COLUMN avatar_loaded_id TEXT;
            """)
        }
    }
}
