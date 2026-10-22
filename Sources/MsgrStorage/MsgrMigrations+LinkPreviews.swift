import GRDB

extension MsgrMigrations {
    /// `v14_link_previews` (MSGR-5.13-IOS), appended AFTER every shipped migration (forward-only):
    /// - `link_previews`: one card per text message (`message_id`, deleted with it), its https `url` and optional
    ///   sanitized `title` / `description`, and `thumbnail_position`, the `attachments` row of its thumbnail (NULL
    ///   without one). Its text lives only in this SQLCipher database, like the body.
    /// - `attachments.role`: `'file'` for every existing and every ordinary file, `'linkPreview'` for a card's
    ///   thumbnail. The thumbnail is a normal attachment row — sealed under its own per-file key, downloaded by
    ///   `AttachmentDownloader` (digest before decrypt), removed with its message by expiry, Delete for me, Report and
    ///   the orphan sweep — but the conversation snapshot, the chat-list summary and the notification preview read
    ///   only `'file'` rows, so it never shows as a photo bubble.
    /// - `preferences.link_previews`: "Generate link previews", on by default (the Generate preview tap is the consent
    ///   to each fetch); a reader that cannot read it treats it as OFF.
    static func registerLinkPreviews(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v14_link_previews") { db in
            try db.execute(sql: """
            CREATE TABLE link_previews (
                message_id TEXT PRIMARY KEY NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                url TEXT NOT NULL,
                title TEXT,
                description TEXT,
                thumbnail_position INTEGER
            );
            ALTER TABLE attachments ADD COLUMN role TEXT NOT NULL DEFAULT 'file';
            ALTER TABLE preferences ADD COLUMN link_previews INTEGER NOT NULL DEFAULT 1;
            """)
        }
    }
}
