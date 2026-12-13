import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC1: a build-8 account (registered Keychain, an ENCRYPTED version-8 database holding identity keys,
/// sessions, prekeys, untitled direct conversations, messages and a username) upgrades through the production open
/// path and the launch-time `ensureLocalProfileKey`, twice, and keeps every byte while gaining exactly one profile key.
final class MsgrMigrationV9Tests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let other = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The tables whose rows a build-8 account must keep, with a stable row order.
    private static let preservedTables = [
        "identity_keys": "address, device_id",
        "sessions": "address, device_id",
        "pre_keys": "id",
        "signed_pre_keys": "id",
        "kyber_pre_keys": "id",
        "prekey_state": "id",
        "conversations": "id",
        "messages": "id",
        "processed_envelopes": "guid",
    ]

    /// Each preserved table's columns, as build 8 had them.
    private func columns(_ db: Database) throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        for table in Self.preservedTables.keys {
            result[table] = try db.columns(in: table).map(\.name)
        }
        return result
    }

    /// Every row of every preserved table over `columns` (build 8's), as SQL values, so "unchanged" means
    /// byte-for-byte. Columns a later migration added (v9_disappearing's, MSGR-5.3-IOS) are pinned by their own tests.
    private func snapshot(_ db: Database, columns: [String: [String]]) throws -> [String: [[DatabaseValue]]] {
        var result: [String: [[DatabaseValue]]] = [:]
        for (table, order) in Self.preservedTables {
            let selected = try XCTUnwrap(columns[table]).joined(separator: ", ")
            result[table] = try Row.fetchAll(db, sql: "SELECT \(selected) FROM \(table) ORDER BY \(order)")
                .map { Array($0.databaseValues) }
        }
        return result
    }

    /// A registered build-8 device: Keychain items as `CredentialStore` writes them plus the dbKey, and an encrypted
    /// `msgr.sqlite` migrated only to `v8_identity_change` with history in it.
    private func build8Account(at url: URL) throws -> InMemoryKeychain {
        let keychain = Fixture.registeredKeychain()
        try keychain.set(Data(repeating: 0x5A, count: MsgrDatabase.keyLength), for: .dbKey)
        try keychain.set(Data("credential".utf8), for: .deviceCredential)
        let key = try XCTUnwrap(try keychain.get(.dbKey))
        var configuration = Configuration()
        configuration.prepareDatabase { db in try MsgrDatabase.applyKey(key, to: db) }
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v8_identity_change")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO identity_keys (address, device_id, identity_key, trust) VALUES (?, 1, X'0511223344', 0);
            INSERT INTO sessions (address, device_id, record) VALUES (?, 1, X'DEADBEEF');
            INSERT INTO pre_keys (id, record) VALUES (7, X'0102');
            INSERT INTO signed_pre_keys (id, record, created_at) VALUES (8, X'0304', 100);
            INSERT INTO kyber_pre_keys (id, record, created_at, last_resort) VALUES (9, X'0506', 100, 1);
            UPDATE prekey_state SET next_key_id = 10, initial_upload_at = 100 WHERE id = 1;
            INSERT INTO conversations (id, kind, recipient_aci) VALUES ('c-peer', 'direct', ?);
            INSERT INTO conversations (id, kind, recipient_aci) VALUES ('c-other', 'direct', ?);
            INSERT INTO messages (id, conversation_id, guid, sender_aci, timestamp, body, kind, direction)
            VALUES ('m1', 'c-peer', 'g1', ?, 10, 'hello', 'text', 'incoming');
            INSERT INTO messages (id, conversation_id, timestamp, body, kind, direction, status)
            VALUES ('m2', 'c-peer', 11, 'hi back', 'text', 'outgoing', 'read');
            INSERT INTO processed_envelopes (guid, processed_at) VALUES ('g1', 10);
            UPDATE preferences SET username = 'mara.42', read_receipts = 0 WHERE id = 1;
            """, arguments: [Self.peer, Self.peer, Self.peer, Self.other, Self.peer])
        }
        try queue.close()
        return keychain
    }

    private func keychainItems(_ keychain: InMemoryKeychain) throws -> [KeychainItem: Data?] {
        var items: [KeychainItem: Data?] = [:]
        for item in [KeychainItem.identityKeyPair, .registrationId, .deviceCredential, .dbKey] {
            items[item] = try keychain.get(item)
        }
        return items
    }

    private func seededRows(
        at url: URL,
        keychain: InMemoryKeychain
    ) throws -> (columns: [String: [String]], rows: [String: [[DatabaseValue]]]) {
        let key = try XCTUnwrap(try keychain.get(.dbKey))
        var configuration = Configuration()
        configuration.prepareDatabase { db in try MsgrDatabase.applyKey(key, to: db) }
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? queue.close() }
        return try queue.read { db in try (columns: columns(db), rows: snapshot(db, columns: columns(db))) }
    }

    func testABuild8AccountUpgradesTwiceKeepingEverythingAndGainingExactlyOneProfileKey() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let keychain = try build8Account(at: url)
        let keychainBefore = try keychainItems(keychain)
        let seeded = try seededRows(at: url, keychain: keychain)

        // Launch 1: the production open (migrates to v9) and the launch-time key creation.
        let first = try MsgrDatabase.open(at: url, keychain: keychain)
        XCTAssertEqual(first.migrationsAppliedAtOpen, [
            "v9_disappearing", "v9_attachments", "v10_groups", "v11_group_confirmation", "v9_profiles", "v9_discovery",
            "v10_discoverability_intent", "v10_interactions_requests", "v12_message_previews", "v13_backups",
            "v14_link_previews", "v13_call_history", "v15_folder_index", "v16_profile_versions", "v16_account_state",
            "v16_contact_names", "v17_onboarding", "v18_extension_notified", "v19_muted", "v19_backup_last_success",
            "v20_nicknames", "v21_in_app_sounds", "v21_backup_paid_media", "v21_stories", "v22_story_replies",
            "v23_story_lists", "v21_notification_lookup", "v24_own_stories", "v25_reaction_notifications",
            "v26_chat_background", "v27_chat_background_revision",
            "v28_chat_background_index",
            "v29_chat_background_photos",
            "v30_pending_shares",
            "v31_pending_shares_conversation",
            "v32_group_avatar",
            "v33_group_wipe", "v34_own_story_videos", "v35_direct_disbands", "v36_screenshot_policy",
            "v34_peer_screenshot_flag",
        ])
        let firstKey = try ProfileStore(database: first).ensureLocalProfileKey()
        XCTAssertEqual(firstKey.count, 32)
        try first.close()

        // Launch 2: nothing to migrate; the key is read back, never replaced.
        let second = try MsgrDatabase.open(at: url, keychain: keychain)
        XCTAssertEqual(second.migrationsAppliedAtOpen, [])
        let secondKey = try ProfileStore(database: second).ensureLocalProfileKey {
            XCTFail("a second launch generated a new key")
            return Data(repeating: 0xFF, count: 32)
        }
        XCTAssertEqual(secondKey, firstKey)

        try second.queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM local_profile"), 1)
            XCTAssertEqual(try Data.fetchOne(db, sql: "SELECT profile_key FROM local_profile"), firstKey)
            XCTAssertEqual(
                try snapshot(db, columns: seeded.columns),
                seeded.rows,
                "identity, session, prekey or message rows changed"
            )
            let prefs = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences"))
            XCTAssertEqual(prefs["username"] as String?, "mara.42")
            XCTAssertEqual(prefs["read_receipts"] as Bool?, false)
            XCTAssertEqual(prefs["find_by_number"] as String?, "everyone")
            XCTAssertEqual(prefs["discoverability_synced"] as Bool?, false)
            XCTAssertNil(
                try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = 'c-peer'"),
                "the upgrade invents no name"
            )
        }
        XCTAssertEqual(try keychainItems(keychain), keychainBefore, "the Keychain (registration, dbKey) was touched")
        try second.close()
    }

    func testAnExistingProfileKeyIsNeverReplaced() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let database = try MsgrDatabase.open(at: url, keychain: InMemoryKeychain())
        let existing = Data(repeating: 0x11, count: 32)
        try database.queue.write { db in
            try db.execute(sql: "INSERT INTO local_profile (id, profile_key) VALUES (1, ?)", arguments: [existing])
        }

        XCTAssertEqual(try ProfileStore(database: database).ensureLocalProfileKey(), existing)
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM local_profile", []), 1)
        try database.close()
    }

    func testTheSchemaRefusesASecondRowAndAWrongLengthKey() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO local_profile (id, profile_key) VALUES (1, zeroblob(32))")
        }
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: "INSERT INTO local_profile (id, profile_key) VALUES (2, zeroblob(32))")
        }, "a second local profile")
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: "UPDATE local_profile SET profile_key = zeroblob(31)")
        }, "a 31-byte key")
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: "INSERT INTO peer_profiles (aci, profile_key) VALUES ('a', zeroblob(33))")
        }, "a 33-byte peer key")
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: "UPDATE preferences SET find_by_number = 'contacts'")
        }, "an unknown find_by_number")
    }

    func testDiscoveredContactsHoldNoNumberOrNameColumn() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue)
        let columns = try queue.read { db in try db.columns(in: "discovered_contacts").map(\.name) }
        XCTAssertEqual(columns, ["number_hash", "aci", "matched_at"])
        let profileColumns = try queue.read { db in try db.columns(in: "local_profile").map(\.name) }
        XCTAssertFalse(profileColumns.contains { $0.contains("number") || $0.contains("phone") })
        XCTAssertEqual(
            // MSGR-5.7-IOS's v10_interactions_requests, then MSGR-4.10-IOS's v12_message_previews, then MSGR-9.3-IOS's
            // v13_backups, MSGR-5.13-IOS's v14_link_previews, MSGR-8.8-IOS's v13_call_history, MSGR-11.50-IOS's
            // v15_folder_index, MSGR-2.15-IOS's v16_profile_versions, MSGR-7.5-IOS's v16_account_state and
            // MSGR-2.12-IOS's v16_contact_names, then MSGR-4.19-IOS's v17_onboarding, MSGR-4.21-IOS's
            // v18_extension_notified, MSGR-18.2-IOS's v19_muted and MSGR-9.4-IOS's v19_backup_last_success, are
            // appended after every shipped migration.
            MsgrMigrations.identifiers.suffix(37),
            [
                "v9_profiles", "v9_discovery", "v10_discoverability_intent", "v10_interactions_requests",
                "v12_message_previews", "v13_backups", "v14_link_previews", "v13_call_history", "v15_folder_index",
                "v16_profile_versions", "v16_account_state", "v16_contact_names", "v17_onboarding",
                "v18_extension_notified", "v19_muted", "v19_backup_last_success", "v20_nicknames",
                "v21_in_app_sounds", "v21_backup_paid_media", "v21_stories", "v22_story_replies", "v23_story_lists",
                "v21_notification_lookup", "v24_own_stories", "v25_reaction_notifications", "v26_chat_background",
                "v27_chat_background_revision",
                "v28_chat_background_index",
                "v29_chat_background_photos",
                "v30_pending_shares",
                "v31_pending_shares_conversation",
                "v32_group_avatar",
                "v33_group_wipe",
                "v34_own_story_videos",
                "v35_direct_disbands",
                "v36_screenshot_policy",
                "v34_peer_screenshot_flag",
            ]
        )
    }
}

/// MSGR-5.3-IOS: `v9_disappearing` adds the sender's per-message timer (`expire_timer_seconds`, nullable), the backup
/// flag (`exclude_from_backup`, default 0) and the new-chat default timer (`preferences.default_timer_seconds`,
/// default 0 = Off) without touching existing rows.
final class MsgrMigrationV9DisappearingTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func upgradedVersion8Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v8_identity_change")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title, timer_seconds) VALUES ('c1', 'direct', 'Ada', 300);
            INSERT INTO messages (id, conversation_id, guid, timestamp, body, kind, direction, expires_at)
            VALUES ('m1', 'c1', 'g1', 5, 'hello', 'text', 'incoming', 99);
            UPDATE preferences SET read_receipts = 0 WHERE id = 1;
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    func testExistingRowsKeepTheirValuesAndGainTheDefaults() throws {
        let queue = try upgradedVersion8Database()

        try queue.read { db in
            let message = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM messages WHERE id = 'm1'"))
            XCTAssertEqual(message["body"] as String?, "hello")
            XCTAssertEqual(message["expires_at"] as Int64?, 99)
            XCTAssertNil(message["expire_timer_seconds"] as Int?)
            XCTAssertEqual(message["exclude_from_backup"] as Int?, 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT timer_seconds FROM conversations"), 300)
            let preferences = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences"))
            XCTAssertEqual(preferences["read_receipts"] as Bool?, false)
            XCTAssertEqual(preferences["default_timer_seconds"] as Int?, 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
        let identifiers = MsgrMigrations.identifiers
        XCTAssertEqual(
            identifiers.firstIndex(of: "v9_disappearing"),
            identifiers.firstIndex(of: "v8_identity_change").map { $0 + 1 },
            "v9_disappearing directly follows the version-8 migrations"
        )
    }

    func testTheNewColumnsAndTheirTypes() throws {
        let queue = try upgradedVersion8Database()

        let messageColumns = try queue.read { db in try db.columns(in: "messages") }
        let timer = try XCTUnwrap(messageColumns.first { $0.name == "expire_timer_seconds" })
        XCTAssertEqual(timer.type, "INTEGER")
        XCTAssertFalse(timer.isNotNull)
        let backup = try XCTUnwrap(messageColumns.first { $0.name == "exclude_from_backup" })
        XCTAssertEqual(backup.type, "INTEGER")
        XCTAssertTrue(backup.isNotNull)

        let preferenceColumns = try queue.read { db in try db.columns(in: "preferences") }
        // v9_disappearing's column directly follows v8's `username`; MSGR-2.9-IOS's find_by_number /
        // discoverability_synced and v10 discoverability_chosen follow it, then MSGR-4.10-IOS's v12 message_previews,
        // then MSGR-9.3-IOS's v13 backup_tier_intent / backup_state, then v14 link_previews, then MSGR-4.19-IOS's
        // v17 onboarding_complete, then MSGR-9.4-IOS's v19 backup_last_success_at, then MSGR-20.5-IOS's v21
        // in_app_sounds and MSGR-9.5-IOS's v21 backup_active_tier, then MSGR-23.3-IOS's v21 stories, so the table has
        // 22 columns.
        XCTAssertEqual(preferenceColumns.map(\.name).firstIndex(of: "default_timer_seconds"), 9)
        XCTAssertEqual(preferenceColumns.count, 22)
        XCTAssertTrue(try XCTUnwrap(preferenceColumns.first { $0.name == "default_timer_seconds" }).isNotNull)
    }

    func testTheBumpTriggerAndCascadeStillHold() throws {
        let queue = try upgradedVersion8Database()

        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, exclude_from_backup)
            VALUES ('m2', 'c1', 50, 'text', 1)
            """)
        }
        XCTAssertEqual(
            try queue.read { db in try Int64.fetchOne(db, sql: "SELECT last_message_at FROM conversations") },
            50
        )
        try queue.write { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "DELETE FROM conversations WHERE id = 'c1'")
        }
        XCTAssertEqual(try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM messages") }, 0)
    }
}
