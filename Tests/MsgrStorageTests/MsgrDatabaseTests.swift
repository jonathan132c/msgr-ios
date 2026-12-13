import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Every migration, in the order a fresh install applies them (kept outside the class for its type-body budget).
private let shippedMigrationOrder = [
    "v1_protocol_stores",
    "v2_conversations_messages",
    "v3_prekey_state",
    "v4_chat_list",
    "v5_conversation",
    "v6_undecryptable",
    "v7_preferences",
    "v8_username",
    "v8_identity_change",
    "v9_disappearing",
    "v9_attachments",
    "v10_groups",
    "v11_group_confirmation",
    "v9_profiles",
    "v9_discovery",
    "v10_discoverability_intent",
    "v10_interactions_requests",
    // MSGR-4.10-IOS: appended after every shipped migration.
    "v12_message_previews",
    // MSGR-9.3-IOS: appended after v12_message_previews.
    "v13_backups",
    // MSGR-5.13-IOS: appended after that.
    "v14_link_previews",
    // MSGR-8.8-IOS: appended after every shipped migration.
    "v13_call_history",
    // MSGR-11.50-IOS: the folder-count index, appended after every shipped migration.
    "v15_folder_index",
    // MSGR-2.15-IOS: the peer profile version token, appended after v15_folder_index.
    "v16_profile_versions",
    // MSGR-7.5-IOS: the account-state sync tables, appended after every shipped migration.
    "v16_account_state",
    // MSGR-2.12-IOS: the chosen contact's name, appended after every shipped migration (so after v16_account_state).
    "v16_contact_names",
    // MSGR-4.19-IOS: the onboarding-complete flag, appended after every shipped migration.
    "v17_onboarding",
    // MSGR-4.21-IOS: the extension-notified message ids, appended after every shipped migration.
    "v18_extension_notified",
    // MSGR-18.2-IOS: the conversation's muted flag, appended after every shipped migration.
    "v19_muted",
    // MSGR-9.4-IOS: the last successful backup's time, appended after every shipped migration (so after v19_muted).
    "v19_backup_last_success",
    // MSGR-18.5-IOS: contact nicknames + the outbox's nickname kind, appended after every shipped migration.
    "v20_nicknames",
    // MSGR-20.5-IOS: the In-app sounds switch, appended after every shipped migration.
    "v21_in_app_sounds",
    // MSGR-9.5-IOS: the confirmed backup provider + paid media accounting, appended after every shipped migration.
    "v21_backup_paid_media",
    // MSGR-23.3-IOS: stories, appended after every shipped migration.
    "v21_stories",
    // MSGR-23.6-IOS: story replies and reactions, appended after every shipped migration.
    "v22_story_replies",
    // MSGR-23.16-IOS: custom story lists, appended after every shipped migration.
    "v23_story_lists",
    // MSGR-4.27-IOS: the extension's recent-envelope lookup index, appended after every shipped migration.
    "v21_notification_lookup",
    // MSGR-23.17-IOS: the account's own posted stories, appended after every shipped migration.
    "v24_own_stories",
    // MSGR-19.5-IOS: owed reaction notifications, appended after every shipped migration.
    "v25_reaction_notifications",
    // MSGR-29.2-IOS: the per-conversation chat background, appended after every shipped migration.
    "v26_chat_background",
    "v27_chat_background_revision",
    "v28_chat_background_index",
    "v29_chat_background_photos",
    "v30_pending_shares",
    "v31_pending_shares_conversation",
    // MSGR-6.16-IOS: the group's decrypted photo, appended after every shipped migration.
    "v32_group_avatar",
    "v33_group_wipe",
    "v34_own_story_videos",
    "v35_direct_disbands",
    "v36_screenshot_policy",
    // MSGR-33.7-IOS: the peer's screenshot flag, appended after every shipped migration.
    "v34_peer_screenshot_flag",
]

final class MsgrDatabaseTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func databaseURL() throws -> URL {
        try Fixture.databaseURL(in: XCTUnwrap(directory))
    }

    /// AC1: the second migration run applies nothing, and SQLCipher (not the system SQLite) is linked.
    func testMigrationsRunTwiceApplyNothingAndCipherVersionIsSet() throws {
        let database = try MsgrDatabase.open(at: databaseURL(), keychain: InMemoryKeychain())

        XCTAssertEqual(database.migrationsAppliedAtOpen, shippedMigrationOrder)
        XCTAssertEqual(database.migrationsAppliedAtOpen, MsgrMigrations.identifiers)
        XCTAssertEqual(try database.migrate(), [], "a second migration run must apply nothing")

        let version = try XCTUnwrap(try database.cipherVersion(), "PRAGMA cipher_version is nil: SQLCipher not linked")
        XCTAssertFalse(version.isEmpty)
    }

    func testReopeningAnExistingDatabaseAppliesNoMigration() throws {
        let url = try databaseURL()
        let keychain = InMemoryKeychain()
        try MsgrDatabase.open(at: url, keychain: keychain).close()

        let reopened = try MsgrDatabase.open(at: url, keychain: keychain)

        XCTAssertEqual(reopened.migrationsAppliedAtOpen, [])
    }

    /// AC2: the file is ciphertext — no SQLite header — and plain SQLite cannot read it.
    func testFileIsCiphertextAndPlainSQLiteCannotOpenIt() throws {
        let url = try databaseURL()
        let keychain = Fixture.registeredKeychain()
        let database = try MsgrDatabase.open(at: url, keychain: keychain)
        let store = MsgrSignalProtocolStore(database: database, keychain: keychain)
        try store.storePreKey(PreKeyRecord(id: 7, privateKey: PrivateKey.generate()), id: 7, context: NullContext())
        try database.close()

        let handle = try FileHandle(forReadingFrom: url)
        let header = try XCTUnwrap(try handle.read(upToCount: 16))
        try handle.close()
        XCTAssertEqual(header.count, 16)
        XCTAssertNotEqual(header, Data("SQLite format 3\0".utf8), "the file starts with the plain SQLite header")

        // Without a key, SQLCipher behaves exactly like plain SQLite.
        var readonly = Configuration()
        readonly.readonly = true
        XCTAssertThrowsError(
            try {
                let plain = try DatabaseQueue(path: url.path, configuration: readonly)
                _ = try plain.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") }
            }()
        ) { error in
            let databaseError = error as? DatabaseError
            XCTAssertEqual(databaseError?.resultCode, .SQLITE_NOTADB, "\(error)")
            XCTAssertTrue(
                databaseError?.message?.contains("file is not a database") ?? false,
                "unexpected message: \(String(describing: databaseError?.message))"
            )
        }

        try assertSystemSQLiteRejects(url)
    }

    /// MSGR-4.5-IOS: a version-3 database holding a conversation and its messages upgrades to v4 keeping them, with
    /// the new columns defaulted (no draft, not a request) and the folders table empty.
    func testAVersion3DatabaseUpgradesToTheChatListSchemaKeepingConversations() throws {
        let queue = try DatabaseQueue(path: databaseURL().path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v3_prekey_state")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title, unread_count, last_message_at)
            VALUES ('c1', 'direct', 'Ada', 3, 5);
            INSERT INTO messages (id, conversation_id, timestamp, body, kind)
            VALUES ('m1', 'c1', 5, 'hello', 'text');
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM conversations WHERE id = 'c1'"))
            XCTAssertEqual(row["title"] as String?, "Ada")
            XCTAssertEqual(row["unread_count"] as Int?, 3)
            XCTAssertEqual(row["last_message_at"] as Int64?, 5)
            XCTAssertNil(row["draft"] as String?)
            XCTAssertEqual(row["message_request"] as Int?, 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM messages"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM folders"), 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
    }

    /// MSGR-4.6-IOS: a version-4 database holding the chat list upgrades to v5 keeping every row; existing messages
    /// read as incoming, unquoted and not system-typed, and the receive tables start empty.
    func testAVersion4DatabaseUpgradesToTheConversationSchemaKeepingMessages() throws {
        let queue = try DatabaseQueue(path: databaseURL().path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v4_chat_list")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title, unread_count) VALUES ('c1', 'direct', 'Ada', 2);
            INSERT INTO messages (id, conversation_id, timestamp, body, status, kind)
            VALUES ('m1', 'c1', 5, 'hello', 'read', 'text');
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM messages WHERE id = 'm1'"))
            XCTAssertEqual(row["body"] as String?, "hello")
            XCTAssertEqual(row["status"] as String?, "read")
            XCTAssertEqual(row["direction"] as String?, "incoming")
            XCTAssertNil(row["quote_text"] as String?)
            XCTAssertNil(row["system_type"] as String?)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT unread_count FROM conversations WHERE id = 'c1'"), 2)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM processed_envelopes"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM conversation_typing"), 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
        // The new CHECK constraints hold.
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, direction) VALUES ('m2', 'c1', 6, 'text', 'up')
            """)
        })
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
            VALUES ('m3', 'c1', 6, 'system', 'x')
            """)
        })
    }

    /// The system `sqlite3` binary (Apple's SQLite, no SQLCipher), when present, also refuses the file.
    /// `Process` exists only on macOS, so on an iOS simulator this check is a no-op (the GRDB check above still runs).
    private func assertSystemSQLiteRejects(_ url: URL) throws {
        #if os(macOS)
            let sqlite = URL(fileURLWithPath: "/usr/bin/sqlite3")
            guard FileManager.default.isExecutableFile(atPath: sqlite.path) else { return }
            let process = Process()
            process.executableURL = sqlite
            process.arguments = [url.path, "SELECT count(*) FROM sqlite_master;"]
            let stderr = Pipe()
            process.standardError = stderr
            process.standardOutput = Pipe()
            try process.run()
            let output = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let message = String(bytes: output, encoding: .utf8) ?? ""
            XCTAssertNotEqual(process.terminationStatus, 0)
            XCTAssertTrue(message.contains("file is not a database"), message)
        #endif
    }

    /// AC5: no dbKey + an existing file is fatal, and neither the file nor the Keychain is touched.
    func testMissingKeyWithExistingFileThrowsAndLeavesTheFileUntouched() throws {
        let url = try databaseURL()
        try MsgrDatabase.open(at: url, keychain: InMemoryKeychain()).close()
        let bytesBefore = try Data(contentsOf: url)
        let modifiedBefore = try modificationDate(url)
        let emptyKeychain = InMemoryKeychain()

        do {
            _ = try MsgrDatabase.open(at: url, keychain: emptyKeychain)
            XCTFail("open succeeded without the key")
        } catch {
            XCTAssertEqual(error, .keyMissingForExistingDatabase)
        }

        XCTAssertEqual(try Data(contentsOf: url), bytesBefore, "the database file was modified")
        XCTAssertEqual(try modificationDate(url), modifiedBefore)
        XCTAssertEqual(emptyKeychain.accounts, [], "a new dbKey was minted over an existing database")
        for suffix in ["-journal", "-wal", "-shm"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + suffix), "\(suffix) sidecar appeared")
        }
    }

    func testFreshDatabaseCreatesA32ByteKeyOnceAndReopenReusesIt() throws {
        let url = try databaseURL()
        let keychain = InMemoryKeychain()
        try MsgrDatabase.open(at: url, keychain: keychain).close()
        let key = try XCTUnwrap(try keychain.get(.dbKey))
        XCTAssertEqual(key.count, MsgrDatabase.keyLength)
        XCTAssertEqual(keychain.accounts, [KeychainItem.dbKey.rawValue])

        let reopened = try MsgrDatabase.open(at: url, keychain: keychain)

        XCTAssertEqual(try keychain.get(.dbKey), key, "reopening replaced the key")
        XCTAssertNotNil(try reopened.cipherVersion())
    }

    func testAKeyThatIsNot32BytesIsRejected() throws {
        let url = try databaseURL()
        let keychain = InMemoryKeychain(seed: [KeychainItem.dbKey.rawValue: Data(repeating: 1, count: 16)])

        do {
            _ = try MsgrDatabase.open(at: url, keychain: keychain)
            XCTFail("open accepted a 16-byte key")
        } catch {
            XCTAssertEqual(error, .invalidKey)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAWrongKeyFailsAtOpen() throws {
        let url = try databaseURL()
        try MsgrDatabase.open(at: url, keychain: InMemoryKeychain()).close()
        let wrong = InMemoryKeychain(seed: [KeychainItem.dbKey.rawValue: Data(repeating: 9, count: 32)])

        do {
            _ = try MsgrDatabase.open(at: url, keychain: wrong)
            XCTFail("open accepted the wrong key")
        } catch {
            XCTAssertEqual(error, .couldNotOpenDatabase)
        }
    }

    func testAKeychainReadFailureNeverMintsAKey() throws {
        let url = try databaseURL()
        let keychain = FailingKeychain()

        do {
            _ = try MsgrDatabase.open(at: url, keychain: keychain)
            XCTFail("open succeeded with an unreadable Keychain")
        } catch {
            XCTAssertEqual(error, .keychainUnavailable)
        }
        XCTAssertEqual(keychain.writes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// MSGR-11.9-IOS: a file-protection failure is thrown as `.couldNotProtectFile`, never swallowed, and no database
    /// is handed out; the step runs after migrations, so a later open finds the schema current.
    func testFileProtectionFailureThrowsAndHandsOutNoDatabase() throws {
        let url = try databaseURL()
        let keychain = InMemoryKeychain()

        do {
            _ = try MsgrDatabase.open(at: url, keychain: keychain, protectFile: { _ in throw ProtectionFailure() })
            XCTFail("open handed out a database whose file protection failed")
        } catch {
            XCTAssertEqual(error, .couldNotProtectFile)
        }

        let reopened = try MsgrDatabase.open(at: url, keychain: keychain)
        XCTAssertEqual(reopened.migrationsAppliedAtOpen, [], "protection must run after migrations, not before")
    }

    func testOpenAppliesFileProtectionToTheDatabaseFile() throws {
        let url = try databaseURL()
        var protected: [URL] = []

        let database = try MsgrDatabase.open(
            at: url,
            keychain: InMemoryKeychain(),
            protectFile: { protected.append($0) }
        )

        XCTAssertEqual(protected, [url], "open must apply file protection exactly once, to the database file")
        XCTAssertNotNil(try database.cipherVersion())
    }

    private func modificationDate(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }
}

/// A Keychain whose every read fails (as on a locked device); counts attempted writes.
private final class FailingKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var writeCount = 0

    var writes: Int {
        lock.withLock { writeCount }
    }

    func set(_: Data, account _: String) throws(KeychainError) {
        lock.withLock { writeCount += 1 }
    }

    func get(account _: String) throws(KeychainError) -> Data? {
        throw .unexpectedStatus(-25308)
    }

    func delete(account _: String) throws(KeychainError) {}
}

/// A file-protection step that always fails, as `setAttributes` would on an unprotectable file.
private struct ProtectionFailure: Error {}
