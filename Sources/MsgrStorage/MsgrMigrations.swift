import GRDB

/// The schema, as forward-only GRDB migrations.
///
/// Invariants: a migration is never edited or removed once shipped — a change is a new migration appended at the end;
/// `eraseDatabaseOnSchemaChange` is never set (it would wipe a user's messages and sessions). Protocol records are
/// opaque `serialize()` bytes; nothing here models a record's fields.
enum MsgrMigrations {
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
        migrator.registerMigration("v4_chat_list") { db in
            // MSGR-4.5-IOS: the chat list. `folders` are the user's chat folders (Work, Family, …), ordered by
            // `position`, names unique case-insensitively; the existing `conversations.folder` column holds a
            // `folders.id` (nil = no folder). `draft` is the unsent composer text the row previews as "Draft: …";
            // `message_request` = 1 marks a conversation from someone the user has not accepted yet — it is counted
            // into the request row and never listed. At most one note-to-self conversation and one direct
            // conversation per aci exist (partial unique indexes). `messages_bump_conversation` moves a conversation's
            // `last_message_at` forward on ANY insert into `messages`, so every writer re-orders the list without
            // knowing about it. Timestamps are ms-epoch, the v3 / PreKeyClock convention.
            try db.execute(sql: """
            CREATE TABLE folders (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                position INTEGER NOT NULL,
                created_at INTEGER NOT NULL
            );
            ALTER TABLE conversations ADD COLUMN draft TEXT;
            ALTER TABLE conversations ADD COLUMN message_request INTEGER NOT NULL DEFAULT 0;
            CREATE UNIQUE INDEX conversations_one_note_to_self ON conversations(kind) WHERE kind = 'noteToSelf';
            CREATE UNIQUE INDEX conversations_direct_aci ON conversations(recipient_aci) WHERE kind = 'direct';
            CREATE INDEX conversations_list_order ON conversations(pinned, last_message_at);
            CREATE TRIGGER messages_bump_conversation AFTER INSERT ON messages
            BEGIN
                UPDATE conversations
                SET last_message_at = MAX(COALESCE(last_message_at, 0), NEW.timestamp)
                WHERE id = NEW.conversation_id;
            END;
            """)
        }
        migrator.registerMigration("v5_conversation") { db in
            // MSGR-4.6-IOS: the conversation screen and the encrypted send/receive path. `processed_envelopes` holds
            // every envelope guid the EnvelopeProcessor applied — its primary key makes a replayed envelope a no-op in
            // the same transaction that applied it. `messages.direction` tells sent from received (existing rows are
            // the chat-list fixture's received previews, hence the 'incoming' default). `messages.status`: on an
            // outgoing row NULL = pending, 'sent' = the server accepted it, then 'delivered' / 'read' from the peer's
            // receipts; on an incoming row it is what THIS device acknowledged ('delivered' once its delivery receipt
            // was submitted, 'read' once viewed). Status only moves forward. `quote_text` is the quoted message's text
            // (the v2 quote_timestamp / quote_author_aci identify it); `system_type` = 'unsupported' marks a content
            // document of an unknown kind, stored as a system row instead of being dropped. `conversation_typing` is
            // the peer's live "is typing" state (ms-epoch time the `started` arrived). `messages_receipt_match` is the
            // index a receipt's (conversation, outgoing, timestamp) match uses.
            try db.execute(sql: """
            CREATE TABLE processed_envelopes (
                guid TEXT PRIMARY KEY NOT NULL,
                processed_at INTEGER NOT NULL
            );
            ALTER TABLE messages ADD COLUMN direction TEXT NOT NULL DEFAULT 'incoming'
                CHECK (direction IN ('incoming', 'outgoing'));
            ALTER TABLE messages ADD COLUMN quote_text TEXT;
            ALTER TABLE messages ADD COLUMN system_type TEXT CHECK (system_type IS NULL OR system_type = 'unsupported');
            CREATE TABLE conversation_typing (
                conversation_id TEXT PRIMARY KEY NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                updated_at INTEGER NOT NULL
            );
            CREATE INDEX messages_receipt_match ON messages(conversation_id, direction, timestamp);
            """)
        }
        migrator.registerMigration("v6_undecryptable") { db in
            // MSGR-4.7-IOS: live delivery. An envelope that fails to decrypt is stored as an Undecryptable system row
            // (`system_type` = 'undecryptable') and acked, so a poison envelope can never block the queue. SQLite
            // cannot ALTER a CHECK constraint, so `messages` is rebuilt as `messages_v6` with the widened CHECK and
            // every other column, default, FK (ON DELETE CASCADE) and UNIQUE kept as v2/v5 declared them. Rows are
            // copied WITH their rowid, so the `ORDER BY timestamp, rowid` tie-breaks (the conversation screen, the chat
            // list's latest message) keep their order. DROP TABLE takes the table's indexes and trigger with it, so
            // `messages_conversation_timestamp` (v2), `messages_bump_conversation` (v4) and `messages_receipt_match`
            // (v5) are recreated verbatim. GRDB defers foreign-key checks for the migration, so the rebuild is safe.
            try db.execute(sql: """
            CREATE TABLE messages_v6 (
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
                system_type TEXT CHECK (system_type IS NULL OR system_type IN ('unsupported', 'undecryptable'))
            );
            INSERT INTO messages_v6 (
                rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
                quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type
            )
            SELECT
                rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
                quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type
            FROM messages;
            DROP TABLE messages;
            ALTER TABLE messages_v6 RENAME TO messages;
            CREATE INDEX messages_conversation_timestamp ON messages(conversation_id, timestamp);
            CREATE INDEX messages_receipt_match ON messages(conversation_id, direction, timestamp);
            CREATE TRIGGER messages_bump_conversation AFTER INSERT ON messages
            BEGIN
                UPDATE conversations
                SET last_message_at = MAX(COALESCE(last_message_at, 0), NEW.timestamp)
                WHERE id = NEW.conversation_id;
            END;
            """)
        }
        migrator.registerMigration("v7_preferences") { db in
            // MSGR-4.8-IOS: the Privacy screen's preferences as ONE typed singleton row (`id` is always 1), seeded with
            // a fresh install's choices. The values are spelled here, not read from `PrivacyPreferences.defaults`, so
            // this migration means the same thing forever even if a later default changes. The registration-lock
            // column is only the server's last confirmed on/off; there is deliberately no column a PIN could go in.
            try db.execute(sql: """
            CREATE TABLE preferences (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                read_receipts INTEGER NOT NULL,
                typing_indicators INTEGER NOT NULL,
                number_visibility TEXT NOT NULL CHECK (number_visibility IN ('nobody', 'myContacts', 'everyone')),
                app_lock INTEGER NOT NULL,
                block_screenshots INTEGER NOT NULL,
                always_relay_calls INTEGER NOT NULL,
                registration_lock INTEGER NOT NULL
            );
            INSERT INTO preferences (
                id, read_receipts, typing_indicators, number_visibility, app_lock, block_screenshots,
                always_relay_calls, registration_lock
            )
            VALUES (1, 1, 1, 'nobody', 0, 1, 0, 0);
            """)
        }
        migrator.registerMigration("v8_username") { db in
            // MSGR-4.9-IOS: the account's confirmed username (`nickname.NN`, canonical lowercase) on the one
            // preferences row. NULL means no username. It is the server's last confirmed answer, written only by
            // PreferencesStore.writeUsername, so a preferences write (an upsert of the other columns) never clears it.
            try db.execute(sql: "ALTER TABLE preferences ADD COLUMN username TEXT")
        }
        migrator.registerMigration("v8_identity_change") { db in
            // MSGR-2.7-IOS: safety numbers. A contact's identity key changing is recorded as a body-less system row
            // (`system_type` = 'identityChanged', "Your safety number with X has changed"). As in v6, SQLite cannot
            // ALTER a CHECK constraint, so `messages` is rebuilt as `messages_v8` with the widened CHECK and every
            // other
            // column, default, FK and UNIQUE exactly as v6 left them; rows are copied WITH their rowid, and the indexes
            // and trigger DROP TABLE takes with it are recreated verbatim.
            try db.execute(sql: """
            CREATE TABLE messages_v8 (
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
                    system_type IS NULL OR system_type IN ('unsupported', 'undecryptable', 'identityChanged')
                )
            );
            INSERT INTO messages_v8 (
                rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
                quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type
            )
            SELECT
                rowid, id, conversation_id, guid, sender_aci, sender_device_id, timestamp, body, status,
                quote_timestamp, quote_author_aci, expires_at, kind, direction, quote_text, system_type
            FROM messages;
            DROP TABLE messages;
            ALTER TABLE messages_v8 RENAME TO messages;
            CREATE INDEX messages_conversation_timestamp ON messages(conversation_id, timestamp);
            CREATE INDEX messages_receipt_match ON messages(conversation_id, direction, timestamp);
            CREATE TRIGGER messages_bump_conversation AFTER INSERT ON messages
            BEGIN
                UPDATE conversations
                SET last_message_at = MAX(COALESCE(last_message_at, 0), NEW.timestamp)
                WHERE id = NEW.conversation_id;
            END;
            """)
        }
        registerAppendedMigrations(&migrator)
        return migrator
    }
}

/// Kept outside the enum body so the migrator stays within SwiftLint's type_body_length.
extension MsgrMigrations {
    /// Every migration after `v8_identity_change`, in registration order.
    static func registerAppendedMigrations(_ migrator: inout DatabaseMigrator) {
        // The shipped feature migrations (v9_disappearing, v9_attachments, the groups, profiles and discoverability
        // ones) run first, in their shipped order; v10_interactions_requests (MSGR-5.7-IOS) follows all of them, so a
        // fresh install and an upgraded device apply the same order.
        registerFeatureMigrations(&migrator)
        registerInteractionsRequests(&migrator)
        // MSGR-4.10-IOS: appended after every shipped migration.
        registerMessagePreviews(&migrator)
        // MSGR-9.3-IOS: appended after v12_message_previews.
        registerSecureBackups(&migrator)
        // MSGR-5.13-IOS: appended after that.
        registerLinkPreviews(&migrator)
        // MSGR-8.8-IOS: call history, appended after every shipped migration (v13_backups and v14_link_previews
        // shipped first), so a fresh install and an upgraded device apply the same order.
        registerCallHistory(&migrator)
        // MSGR-11.50-IOS: the folder-count index, appended after every shipped migration (so after v13_call_history).
        registerFolderIndex(&migrator)
        // MSGR-2.15-IOS: the peer profile version token, appended after v15_folder_index.
        registerProfileVersions(&migrator)
        // MSGR-7.5-IOS: the account-state sync tables, appended after every shipped migration (so after
        // v16_profile_versions).
        registerAccountState(&migrator)
        // MSGR-2.12-IOS: the chosen contact's name as the display-name fallback, appended after every shipped
        // migration (so after v16_account_state).
        registerContactNames(&migrator)
        // MSGR-4.19-IOS: the onboarding-complete flag, appended after every shipped migration (so after
        // v16_contact_names).
        registerOnboarding(&migrator)
        // MSGR-4.21-IOS: the extension-notified message ids, appended after every shipped migration (so after
        // v17_onboarding).
        registerExtensionNotified(&migrator)
        // MSGR-18.2-IOS: the conversation's muted flag, appended after every shipped migration (so after
        // v18_extension_notified).
        registerMuted(&migrator)
        // MSGR-9.4-IOS: the last successful backup's time, appended after every shipped migration (so after
        // v19_muted).
        registerBackupLastSuccess(&migrator)
        // MSGR-18.5-IOS: contact nicknames + the outbox's 'nickname' kind, appended after every shipped migration (so
        // after v19_backup_last_success).
        registerNicknames(&migrator)
        // MSGR-20.5-IOS: the In-app sounds switch, appended after every shipped migration (so after
        // v20_nicknames).
        registerInAppSounds(&migrator)
        // MSGR-9.5-IOS: the confirmed backup provider + paid media upload accounting, appended after every shipped
        // migration (so after v20_nicknames).
        registerBackupPaidMedia(&migrator)
        // MSGR-23.3-IOS: stories, appended after every shipped migration (so after v21_backup_paid_media).
        registerStories(&migrator)
        // MSGR-23.6-IOS: story replies and reactions, appended after every shipped migration (so after v21_stories).
        registerStoryReplies(&migrator)
        // MSGR-23.16-IOS: custom story lists, appended after every shipped migration (so after v22_story_replies).
        registerStoryLists(&migrator)
        // MSGR-4.27-IOS: the extension's lookup index, appended after every shipped one (so after v23_story_lists).
        registerNotificationLookup(&migrator)
        // MSGR-23.17-IOS: own posted stories, appended after every shipped migration (so after the lookup index).
        registerOwnStories(&migrator)
        // MSGR-19.5-IOS: owed reaction notifications, appended after every shipped migration (so after
        // v24_own_stories).
        registerReactionNotifications(&migrator)
        // MSGR-29.2-IOS: the per-conversation chat background, appended after every shipped migration (so after
        // v25_reaction_notifications).
        registerChatBackground(&migrator)
        // MSGR-28.4-IOS: the share extension's pending hand-off, appended after every shipped migration (so after
        // v29_chat_background_photos).
        registerPendingShares(&migrator)
        // MSGR-11.207-IOS: the index the pending shares' ON DELETE CASCADE searches, appended after v30_pending_shares.
        registerPendingSharesConversationIndex(&migrator)
        // MSGR-6.16-IOS: the group's decrypted photo, appended after every shipped migration (so after
        // v31_pending_shares_conversation).
        registerGroupAvatar(&migrator)
        // MSGR-33.15-IOS: wiped-group tombstones + unconfirmed disbands, appended after every shipped migration (so
        // after v32_group_avatar).
        registerGroupWipe(&migrator)
        registerOwnStoryVideos(&migrator)
        migrator.registerMigration("v35_direct_disbands") { db in
            try db.execute(sql: "CREATE TABLE direct_disbands (peer TEXT PRIMARY KEY, cutoff INTEGER NOT NULL)")
        }
        // MSGR-33.10-IOS: the per-chat screenshot requirement and the group flag, appended after every shipped
        // migration (so after v35_direct_disbands).
        registerScreenshotPolicy(&migrator)
        // MSGR-33.16-IOS: the received per-device lock reports and the last state sent, appended after v36.
        registerScreenshotLock(&migrator)
        // MSGR-33.7-IOS: the peer's published screenshot flag, appended after v37.
        registerPeerScreenshotFlag(&migrator)
    }
}
