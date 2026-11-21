import GRDB

extension MsgrMigrations {
    /// `v22_story_replies` (MSGR-23.6-IOS), appended AFTER every shipped migration (so after `v21_stories`):
    ///
    /// - `messages` is rebuilt (as in v6 / v8 / v10 / v13: SQLite cannot ALTER a CHECK constraint) to widen
    ///   `system_type` with 'storyReaction' — a story reaction's row in the 1:1 conversation, its emoji in `body`.
    ///   Every column, rowid and id is kept, and the indexes and the `messages_bump_conversation` trigger DROP TABLE
    ///   takes with it are recreated verbatim. The tables that reference `messages(id)` survive the DROP because the
    ///   migrator runs each migration with foreign keys disabled and every `id` is kept.
    /// - Five nullable story columns, all NULL on every existing row: the story a reply text or a story reaction names
    ///   (`story_author_aci`, `story_timestamp` — the wire's `storyContext` / reaction target), and what the
    ///   conversation shows of it, resolved once when the row is written (the story itself expires and is deleted):
    ///   `story_kind` ('text' / 'photo' / 'video', NULL when this device never held the story), `story_excerpt` (a
    ///   text story's first line) and `story_expires_at` (the stored story's expiry, else its timestamp + 24 h).
    static func registerStoryReplies(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v22_story_replies") { db in
            try db.execute(sql: v22Messages)
        }
    }

    /// The `messages` rebuild: the widened system_type CHECK and the story columns; every v13 column, rowid, index and
    /// the trigger kept.
    private static let v22Messages = """
    CREATE TABLE messages_v22 (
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
            OR system_type IN (
                'unsupported', 'undecryptable', 'identityChanged', 'droppedContent',
                'missedVoiceCall', 'missedVideoCall', 'storyReaction'
            )
        ),
        expire_timer_seconds INTEGER,
        exclude_from_backup INTEGER NOT NULL DEFAULT 0,
        edited_at INTEGER,
        story_author_aci TEXT,
        story_timestamp INTEGER,
        story_kind TEXT CHECK (story_kind IS NULL OR story_kind IN ('text', 'photo', 'video')),
        story_excerpt TEXT,
        story_expires_at INTEGER
    );
    INSERT INTO messages_v22 (
        rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
        quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type,
        expire_timer_seconds, exclude_from_backup, edited_at
    )
    SELECT
        rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
        quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type,
        expire_timer_seconds, exclude_from_backup, edited_at
    FROM messages;
    DROP TABLE messages;
    ALTER TABLE messages_v22 RENAME TO messages;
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
}
