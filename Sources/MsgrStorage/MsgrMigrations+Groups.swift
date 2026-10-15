import GRDB

extension MsgrMigrations {
    /// `v10_groups` (MSGR-6.3-IOS): groups. A group's conversation is an existing `conversations` row of kind `group`
    /// (v2 already allows it): its `title` is the group name and its `timer_seconds` the disappearing-message timer, so
    /// the chat list, the conversation screen and the expiry job need nothing new. `groups` holds the rest of the
    /// decrypted group state and what only this device knows:
    /// - `id` is the server's group id (lowercase UUID; also the sender-key distribution id);
    /// - `group_key` is the 32-byte key the `stateCiphertext` is sealed under (NULL until a member's `groupKey`
    ///   document arrives); it never leaves this encrypted database except inside a 1:1 Signal message;
    /// - `revision` is the server revision the local copy reflects (PATCH carries it);
    /// - the four permission columns are the server's `admins` / `members` levels;
    /// - `invite_link_id` is the minted link (NULL = none), `invite_link_approval` whether joins wait for an admin;
    /// - `membership` is this device's own standing (`pending` after a join that waits for approval, `left`);
    /// - `sender_key_distributed` = 1 once this device's sender key went to every member; a removal or rotation clears
    ///   it (and every `sender_keys` row of the group), so the next send redistributes.
    /// `group_key_pending` lists the members this device still owes the CURRENT group key: they are added before a
    /// key fan-out starts and removed once their 1:1 `groupKey` was accepted, so a failure (or a crash) part-way
    /// through leaves exactly who never got it, and the next group send re-delivers to them.
    /// `group_members` is the roster as the server last served it: `role` mirrors the server's
    /// `admin` / `member` / `pending`; `member_id` is an opaque local handle the screens use instead of the aci;
    /// `display_name` and `label` (the role line, "Floor 3 rep") are local-only. Group system rows ("Ines added Priya",
    /// "You changed the group name") are body-carrying `system` rows like the v9 timer rows, so the `messages` CHECKs
    /// need no rebuild.
    static func registerGroups(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v10_groups") { db in
            try db.execute(sql: """
            CREATE TABLE groups (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL UNIQUE REFERENCES conversations(id) ON DELETE CASCADE,
                group_key BLOB,
                revision INTEGER NOT NULL DEFAULT 0,
                description TEXT NOT NULL DEFAULT '',
                avatar_attachment_id TEXT,
                add_members TEXT NOT NULL DEFAULT 'members' CHECK (add_members IN ('admins', 'members')),
                send_messages TEXT NOT NULL DEFAULT 'members' CHECK (send_messages IN ('admins', 'members')),
                edit_info TEXT NOT NULL DEFAULT 'admins' CHECK (edit_info IN ('admins', 'members')),
                pin_messages TEXT NOT NULL DEFAULT 'admins' CHECK (pin_messages IN ('admins', 'members')),
                invite_link_id TEXT,
                invite_link_approval INTEGER NOT NULL DEFAULT 0,
                membership TEXT NOT NULL DEFAULT 'member' CHECK (membership IN ('member', 'pending', 'left')),
                sender_key_distributed INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE group_members (
                group_id TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
                aci TEXT NOT NULL,
                member_id TEXT NOT NULL UNIQUE,
                role TEXT NOT NULL CHECK (role IN ('admin', 'member', 'pending')),
                position INTEGER NOT NULL,
                display_name TEXT,
                label TEXT,
                PRIMARY KEY (group_id, aci)
            );
            CREATE TABLE group_key_pending (
                group_id TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
                aci TEXT NOT NULL,
                PRIMARY KEY (group_id, aci)
            );
            """)
        }
        // `v11_group_confirmation`: `server_confirmed` = 0 marks a placeholder group (seeded by an unverified 1:1
        // `groupKey` or group text for an unknown id). Such a group takes the next `groupKey` from any sender, so a
        // planted key can never block the real admin's; `GroupManager.refresh` sets it to 1 once the server's state
        // opens under the stored key. Rows stored before v11 default to 1 (confirmed).
        migrator.registerMigration("v11_group_confirmation") { db in
            try db.execute(sql: "ALTER TABLE groups ADD COLUMN server_confirmed INTEGER NOT NULL DEFAULT 1")
        }
    }
}
