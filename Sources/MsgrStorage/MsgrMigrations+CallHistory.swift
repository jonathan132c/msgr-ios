import GRDB

extension MsgrMigrations {
    /// `v13_call_history` (MSGR-8.8-IOS): the call-history record this ticket owns, appended AFTER every shipped
    /// migration (forward-only).
    ///
    /// - `messages` is rebuilt (as in v6 / v8 / v10: SQLite cannot ALTER a CHECK constraint) to widen `system_type`
    ///   with 'missedVoiceCall' / 'missedVideoCall', the conversation's missed-call rows. Every column, rowid and id is
    ///   kept, and the indexes and the `messages_bump_conversation` trigger DROP TABLE takes with it are recreated
    ///   verbatim. The tables that reference `messages(id)` (attachments, reactions, message_edits, pins and
    ///   v14_link_previews' link_previews, which runs before it) survive the
    ///   DROP because the migrator runs each migration with foreign keys disabled and every `id` is kept.
    /// - `call_history`: ONE row per `call_id` (the primary key, so a replayed callId can never add a second one):
    ///   the peer, its direct conversation, direction, media kind, the started / connected / ended times (ms-epoch)
    ///   and the outcome. There is deliberately no column that could hold an SDP, an ICE candidate or key material.
    ///   `message_id` names the conversation's missed-call row, if one was inserted. Created AFTER the rebuild so DROP
    ///   TABLE never touches it.
    static func registerCallHistory(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v13_call_history") { db in
            try db.execute(sql: v13Messages)
            try db.execute(sql: v13CallHistory)
        }
    }

    /// The `messages` rebuild: the widened system_type CHECK; every v10 column, rowid, index and the trigger kept.
    private static let v13Messages = """
    CREATE TABLE messages_v13 (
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
                'missedVoiceCall', 'missedVideoCall'
            )
        ),
        expire_timer_seconds INTEGER,
        exclude_from_backup INTEGER NOT NULL DEFAULT 0,
        edited_at INTEGER
    );
    INSERT INTO messages_v13 (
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
    ALTER TABLE messages_v13 RENAME TO messages;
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

    /// The call-history table: metadata only, never SDP, ICE or keys.
    private static let v13CallHistory = """
    CREATE TABLE call_history (
        call_id TEXT PRIMARY KEY NOT NULL,
        peer_aci TEXT NOT NULL,
        conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        direction TEXT NOT NULL CHECK (direction IN ('incoming', 'outgoing')),
        video INTEGER NOT NULL CHECK (video IN (0, 1)),
        started_at INTEGER NOT NULL,
        connected_at INTEGER,
        ended_at INTEGER,
        outcome TEXT NOT NULL CHECK (
            outcome IN ('missed', 'completed', 'declined', 'unanswered', 'busy', 'failed')
        ),
        message_id TEXT REFERENCES messages(id) ON DELETE SET NULL
    );
    CREATE INDEX call_history_started ON call_history(started_at);
    """
}
