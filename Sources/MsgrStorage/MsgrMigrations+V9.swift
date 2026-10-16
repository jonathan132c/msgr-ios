import GRDB

extension MsgrMigrations {
    /// MSGR-2.9-IOS: private profiles and contact discovery.
    static func registerV9(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v9_profiles") { db in
            // MSGR-2.9-IOS: private profiles. Three parts, each additive, so a build-8 database (registered, with
            // sessions, messages and untitled direct conversations) upgrades in place and keeps every row:
            //
            // - `local_profile` is ONE row (`id` is always 1) holding this account's own profile: the 32-byte profile
            //   key that encrypts it (`ProfileCipher`), the name / about text / avatar JPEG as the user last saved
            //   them, the server's `avatarKey` for the uploaded avatar, and `needs_upload` = 1 while the server has
            //   not confirmed the latest save (a failed `PUT /profile` retries on the next launch or foreground). The
            //   migration inserts NO row and so no key: the key is created by `ProfileStore.ensureLocalProfileKey`
            //   with `INSERT OR IGNORE`, at every registered launch, so an upgraded account and a fresh registration
            //   both get exactly one key, a second call never replaces it, and the key generation stays testable.
            //   The CHECK refuses any key that is not exactly 32 bytes.
            // - `peer_profiles` is one row per peer aci (lowercase): the profile key the peer shared inside an
            //   encrypted message (NULL until one arrives), the decrypted name / about / avatar of the last successful
            //   fetch, the validated username this device used to start the conversation (the local fallback name),
            //   and the fetch schedule: `needs_fetch` = 1 while a fetch is owed (a new or changed key), `fetched_at`
            //   the last success, `next_fetch_at` / `fetch_attempts` the backoff after a transient failure. Every
            //   write recomputes the direct conversation's `title` in the same transaction (`PeerProfileStore`).
            // - `preferences` gains `find_by_number` ("Who can find me by number", 'everyone' — the server's own
            //   default — or 'nobody') and `discoverability_synced`, which is 1 only once the server answered 2xx
            //   to `PUT /accounts/discoverability` for the stored value, so an unsynced choice is re-sent.
            try db.execute(sql: """
            CREATE TABLE local_profile (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                profile_key BLOB NOT NULL CHECK (length(profile_key) = 32),
                name TEXT,
                about TEXT,
                avatar BLOB,
                avatar_key TEXT,
                needs_upload INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER
            );
            CREATE TABLE peer_profiles (
                aci TEXT PRIMARY KEY NOT NULL,
                profile_key BLOB CHECK (profile_key IS NULL OR length(profile_key) = 32),
                name TEXT,
                about TEXT,
                avatar BLOB,
                username TEXT,
                fetched_at INTEGER,
                next_fetch_at INTEGER,
                fetch_attempts INTEGER NOT NULL DEFAULT 0,
                needs_fetch INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX peer_profiles_pending ON peer_profiles(needs_fetch, next_fetch_at);
            ALTER TABLE preferences ADD COLUMN find_by_number TEXT NOT NULL DEFAULT 'everyone'
                CHECK (find_by_number IN ('everyone', 'nobody'));
            ALTER TABLE preferences ADD COLUMN discoverability_synced INTEGER NOT NULL DEFAULT 0;
            """)
        }
        migrator.registerMigration("v9_discovery") { db in
            // MSGR-2.9-IOS: contact discovery's matches. One row per matched number HASH (the base64 HMAC-SHA256 the
            // server compared, never the number) and the aci it belongs to, with the ms-epoch time it matched. No raw
            // number and no contact name is ever stored: the picker reads names from Contacts in memory only.
            try db.execute(sql: """
            CREATE TABLE discovered_contacts (
                number_hash TEXT PRIMARY KEY NOT NULL,
                aci TEXT NOT NULL,
                matched_at INTEGER NOT NULL
            );
            """)
        }
    }
}
