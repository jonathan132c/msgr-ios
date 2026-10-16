import GRDB

extension MsgrMigrations {
    /// `v10_interactions_requests` (MSGR-5.7-IOS): reactions, edits, pins, message requests and blocks. It runs
    /// after `v9_disappearing` (MSGR-5.3-IOS) and `v9_attachments` (MSGR-5.5-IOS), both already shipped, so the
    /// rebuild below keeps v9_disappearing's columns and index. `v9_attachments` added no `messages` column; its
    /// `attachments` rows reference `messages(id)` and survive the DROP TABLE because the migrator runs each
    /// migration with foreign keys disabled (deferred check before commit), the rebuilt table keeping every `id`.
    ///
    /// - `conversations.request_state` ('pending' | 'accepted') replaces v4's `message_request` flag, which is
    ///   backfilled into it (1 -> 'pending', 0 -> 'accepted') and no longer read. A conversation an incoming envelope
    ///   created from an unknown aci is 'pending': counted into the request row, never listed, no receipt or typing
    ///   indicator sent. `conversations.blocked` (0 / 1) is the local block flag, kept apart from the request state so
    ///   that Unblock returns a chat to exactly where it was; `GET /accounts/blocks` reconciles it on every launch.
    /// - `messages` is rebuilt (as in v6 / v8: SQLite cannot ALTER a CHECK constraint) to widen `system_type` with
    ///   'droppedContent' (a refused edit) and to add `edited_at` (ms-epoch of the last accepted edit, NULL = never
    ///   edited). Rows keep their rowid and v9's `expire_timer_seconds` / `exclude_from_backup`; the indexes (v9's
    ///   `messages_expires_at` among them) and the trigger DROP TABLE takes with it are recreated verbatim.
    /// - `reactions`: one row per (message, sender) — a new reaction replaces the sender's old one.
    /// - `message_edits`: every replaced body, oldest first, for the Edited history.
    /// - `pins`: the conversation's pinned messages (at most 3, enforced by `MessageStore`).
    /// - `reports`: `{aci, reported_at}` kept on this device for a future server route.
    /// The new tables reference `messages(id)` ON DELETE CASCADE, so deleting a conversation's messages (Report) takes
    /// its reactions, edits and pins with it. They are created AFTER the rebuild, so DROP TABLE never touches them.
    static func registerInteractionsRequests(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v10_interactions_requests") { db in
            try db.execute(sql: v10Conversations)
            try db.execute(sql: v10Messages)
            try db.execute(sql: v10Tables)
        }
    }

    /// The request state (backfilled from `message_request`) and the block flag.
    private static let v10Conversations = """
    ALTER TABLE conversations ADD COLUMN request_state TEXT NOT NULL DEFAULT 'accepted'
        CHECK (request_state IN ('pending', 'accepted'));
    UPDATE conversations SET request_state = 'pending' WHERE message_request = 1;
    ALTER TABLE conversations ADD COLUMN blocked INTEGER NOT NULL DEFAULT 0;
    """

    /// The `messages` rebuild: the widened system_type CHECK and `edited_at`; rowids, v9's timer columns, indexes and
    /// trigger kept.
    private static let v10Messages = """
    CREATE TABLE messages_v10 (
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
        kind TEXT NOT NULL CHECK (kind IN ('text', 'system')),
        direction TEXT NOT NULL DEFAULT 'incoming' CHECK (direction IN ('incoming', 'outgoing')),
        quote_text TEXT,
        system_type TEXT CHECK (
            system_type IS NULL
            OR system_type IN ('unsupported', 'undecryptable', 'identityChanged', 'droppedContent')
        ),
        expire_timer_seconds INTEGER,
        exclude_from_backup INTEGER NOT NULL DEFAULT 0,
        edited_at INTEGER
    );
    INSERT INTO messages_v10 (
        rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
        quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type,
        expire_timer_seconds, exclude_from_backup
    )
    SELECT
        rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
        quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type,
        expire_timer_seconds, exclude_from_backup
    FROM messages;
    DROP TABLE messages;
    ALTER TABLE messages_v10 RENAME TO messages;
    CREATE INDEX messages_conversation_timestamp ON messages(conversation_id, timestamp);
    CREATE INDEX messages_receipt_match ON messages(conversation_id, direction, timestamp);
    CREATE INDEX messages_expires_at ON messages(expires_at) WHERE expires_at IS NOT NULL;
    CREATE TRIGGER messages_bump_conversation AFTER INSERT ON messages
    BEGIN
        UPDATE conversations
        SET last_message_at = MAX(COALESCE(last_message_at, 0), NEW.timestamp)
        WHERE id = NEW.conversation_id;
    END;
    """

    /// The new tables, created after the rebuild so DROP TABLE never touches them.
    private static let v10Tables = """
    CREATE TABLE reactions (
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        sender_aci TEXT NOT NULL,
        emoji TEXT NOT NULL,
        reacted_at INTEGER NOT NULL,
        PRIMARY KEY (message_id, sender_aci)
    );
    CREATE TABLE message_edits (
        id INTEGER PRIMARY KEY,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        old_body TEXT,
        edited_at INTEGER NOT NULL
    );
    CREATE INDEX message_edits_message ON message_edits(message_id);
    CREATE TABLE pins (
        message_id TEXT PRIMARY KEY NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        pinned_at INTEGER NOT NULL
    );
    CREATE INDEX pins_conversation ON pins(conversation_id, pinned_at);
    CREATE TABLE reports (
        id INTEGER PRIMARY KEY,
        aci TEXT NOT NULL,
        reported_at INTEGER NOT NULL
    );
    """
}
