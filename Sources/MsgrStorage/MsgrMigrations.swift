import GRDB

/// The schema, as forward-only GRDB migrations.
///
/// Invariants: a migration is never edited or removed once shipped — a change is a new migration appended at the end;
/// `eraseDatabaseOnSchemaChange` is never set (it would wipe a user's messages and sessions). Protocol records are
/// opaque `serialize()` bytes; nothing here models a record's fields.
enum MsgrMigrations {
    /// The identifiers, in application order.
    static let identifiers = ["v1_protocol_stores", "v2_conversations_messages"]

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
        return migrator
    }
}
