import GRDB

/// The schema, as forward-only GRDB migrations.
///
/// Invariants: a migration is never edited or removed once shipped — a change is a new migration appended at the end;
/// `eraseDatabaseOnSchemaChange` is never set (it would wipe a user's messages and sessions). Protocol records are
/// opaque `serialize()` bytes; nothing here models a record's fields.
enum MsgrMigrations {
    /// The identifiers, in application order.
    static let identifiers = ["v1_protocol_stores", "v2_conversations_messages", "v3_prekey_state"]

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_protocol_stores") { db in
            try db.execute(sql: """
            CREATE TABLE identity_keys (
                address TEXT NOT NULL,
                device_id INTEGER NOT NULL,
                identity_key BLOB NOT NULL,
                trust INTEGER NOT NULL,
                PRIMARY KEY (address, device_id)
            );
            CREATE TABLE sessions (
                address TEXT NOT NULL,
                device_id INTEGER NOT NULL,
                record BLOB NOT NULL,
                PRIMARY KEY (address, device_id)
            );
            CREATE TABLE pre_keys (
                id INTEGER PRIMARY KEY,
                record BLOB NOT NULL
            );
            CREATE TABLE signed_pre_keys (
                id INTEGER PRIMARY KEY,
                record BLOB NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE kyber_pre_keys (
                id INTEGER PRIMARY KEY,
                record BLOB NOT NULL,
                created_at INTEGER NOT NULL,
                used INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE sender_keys (
                sender TEXT NOT NULL,
                device_id INTEGER NOT NULL,
                distribution_id TEXT NOT NULL,
                record BLOB NOT NULL,
                PRIMARY KEY (sender, device_id, distribution_id)
            );
            """)
        }
        migrator.registerMigration("v2_conversations_messages") { db in
            try db.execute(sql: """
            CREATE TABLE conversations (
                id TEXT PRIMARY KEY NOT NULL,
                kind TEXT NOT NULL CHECK (kind IN ('direct', 'group', 'noteToSelf')),
                recipient_aci TEXT,
                title TEXT,
                unread_count INTEGER NOT NULL DEFAULT 0,
                pinned INTEGER NOT NULL DEFAULT 0,
                folder TEXT,
                last_message_at INTEGER,
                timer_seconds INTEGER
            );
            CREATE TABLE messages (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                guid TEXT UNIQUE,
                sender_aci TEXT,
                sender_device_id INTEGER,
                timestamp INTEGER NOT NULL,
                body TEXT,
                status TEXT CHECK (status IN ('sent', 'delivered', 'read')),
                quote_timestamp INTEGER,
                quote_author_aci TEXT,
                expires_at INTEGER,
                kind TEXT NOT NULL CHECK (kind IN ('text', 'system'))
            );
            CREATE INDEX messages_conversation_timestamp ON messages(conversation_id, timestamp);
            """)
        }
        migrator.registerMigration("v3_prekey_state") { db in
            // MSGR-4.4-IOS: the prekey lifecycle. `prekey_state` is one row (id = 1): the one monotonic key-id counter
            // shared by every key kind (advanced and committed BEFORE any key is generated, so an id is never handed
            // out twice, and a later batch's ids all sit above an earlier batch's), the current and
            // last-uploaded signed / last-resort ids, the identity the state belongs to, and the ms-epoch timestamps
            // of the initial upload, the last rotation and the last count check. `kyber_pre_keys.last_resort` marks
            // the last-resort Kyber record, which is never marked used; `kyber_base_keys_seen` refuses a replayed
            // (last-resort id, signed prekey id, base key) triple instead.
            try db.execute(sql: """
            ALTER TABLE kyber_pre_keys ADD COLUMN last_resort INTEGER NOT NULL DEFAULT 0;
            CREATE TABLE prekey_state (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                next_key_id INTEGER NOT NULL DEFAULT 1,
                current_signed_pre_key_id INTEGER,
                current_last_resort_kyber_id INTEGER,
                uploaded_signed_pre_key_id INTEGER,
                uploaded_last_resort_kyber_id INTEGER,
                identity_key BLOB,
                initial_upload_at INTEGER,
                last_rotation_at INTEGER,
                last_count_check_at INTEGER
            );
            INSERT INTO prekey_state (id) VALUES (1);
            CREATE TABLE kyber_base_keys_seen (
                kyber_id INTEGER NOT NULL,
                signed_pre_key_id INTEGER NOT NULL,
                base_key BLOB NOT NULL,
                PRIMARY KEY (kyber_id, signed_pre_key_id, base_key)
            );
            """)
        }
        return migrator
    }
}
