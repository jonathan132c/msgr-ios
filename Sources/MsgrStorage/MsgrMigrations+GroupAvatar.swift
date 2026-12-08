import GRDB

extension MsgrMigrations {
    /// `v32_group_avatar` (MSGR-6.16-IOS), appended AFTER every shipped migration (so after
    /// `v31_pending_shares_conversation`): the group's decrypted photo. `group_avatars.avatar` is the JPEG opened
    /// from the `avatarAttachmentId` blob (docs/content-schema.md "Group state"), one row per group that has one.
    /// It lives in its OWN table (the v29 `chat_background_photos` pattern), never in the hot `groups` row, so
    /// `GroupStore.fetch` (every refresh before a group send) and every `UPDATE groups` (save, key rotation,
    /// sender-key flags, revisions) never copies or rewrites up to 32 MiB of photo pages.
    /// `groups.avatar_loaded_id` is the attachment id those bytes came from — an equality token like
    /// `peer_profiles.profile_version`, so an unchanged id costs no download and a changed one replaces the photo.
    /// Written only by `GroupStore.setAvatar` / `clearAvatar`, together in one transaction; `GroupStore.save` never
    /// touches either, so a rename or any other re-save keeps the photo.
    static func registerGroupAvatar(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v32_group_avatar") { db in
            try db.execute(sql: """
            ALTER TABLE groups ADD COLUMN avatar_loaded_id TEXT;
            CREATE TABLE group_avatars (
                group_id TEXT PRIMARY KEY NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
                avatar BLOB NOT NULL
            );
            """)
        }
    }
}
