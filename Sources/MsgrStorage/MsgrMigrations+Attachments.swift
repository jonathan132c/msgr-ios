import GRDB

extension MsgrMigrations {
    /// `v9_attachments` (MSGR-5.5-IOS), registered after `v8_identity_change`. Kept in its own extension so the
    /// migration list stays within the type-body budget; it is still appended in order by `migrator`.
    static func registerAttachments(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v9_attachments") { db in
            // MSGR-5.5-IOS: attachments. An attachment message stays a `messages` row of kind 'text' (its `body` is
            // the optional caption, NULL without one — the column always allowed it), so no rebuild of `messages` and
            // its indexes / trigger is needed (it runs after v8_identity_change's rebuild, so the FK binds the final
            // `messages`); its files are child rows here, in document order (`position`), deleted
            // with the message. `remote_id` is the object-store id; `size` the PLAINTEXT bytes; `duration_ms` a voice
            // message's length; `digest` the SHA-256 of the transport ciphertext. `transport_key` / `transport_nonce`
            // (the key the sender put inside the Signal envelope) are kept only while the download is `pending` and
            // nulled once the file is `stored` re-sealed under its own per-file `file_key` / `file_nonce` in
            // `local_file` (Application Support/attachments/<uuid>). These keys live only in this SQLCipher database.
            // `consumed` is a view-once file that was opened and deleted; `failed` one whose digest or tag did not
            // verify. `waveform` is a voice message's 24 bars, computed once.
            try db.execute(sql: """
            CREATE TABLE attachments (
                message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                remote_id TEXT,
                content_type TEXT NOT NULL,
                file_name TEXT,
                size INTEGER NOT NULL,
                duration_ms INTEGER,
                width INTEGER,
                height INTEGER,
                view_once INTEGER NOT NULL,
                digest BLOB NOT NULL,
                transport_key BLOB,
                transport_nonce BLOB,
                local_file TEXT,
                file_key BLOB,
                file_nonce BLOB,
                state TEXT NOT NULL CHECK (state IN ('pending', 'stored', 'failed', 'consumed')),
                waveform BLOB,
                PRIMARY KEY (message_id, position)
            );
            CREATE INDEX attachments_state ON attachments(state);
            """)
        }
    }
}
