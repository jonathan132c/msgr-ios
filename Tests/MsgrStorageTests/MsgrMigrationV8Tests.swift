import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// The two version-8 migrations.
///
/// MSGR-4.9-IOS: `v8_username` adds a nullable `username` column to the existing `preferences` row without touching
/// the stored choices; NULL means the account has no username.
///
/// MSGR-2.7-IOS: `v8_identity_change` rebuilds `messages` to accept the 'identityChanged' system_type. A version-7
/// database keeps every row, its rowid and every column; the indexes and the bump trigger are recreated; the cascade
/// and the guid UNIQUE still hold; an unknown system_type is still refused.
final class MsgrMigrationV8Tests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A version-7 database holding three messages inserted out of rowid order, migrated to the latest schema.
    private func upgradedVersion7Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v7_preferences")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title, last_message_at) VALUES ('c1', 'direct', 'Ada', 5);
            INSERT INTO messages (
                rowid, id, conversation_id, guid, timestamp, body, kind, direction, status, quote_text
            )
            VALUES (7, 'm-late', 'c1', 'g7', 5, 'second', 'text', 'outgoing', 'sent', 'q');
            INSERT INTO messages (rowid, id, conversation_id, guid, timestamp, body, kind, direction)
            VALUES (3, 'm-early', 'c1', 'g3', 5, 'first', 'text', 'incoming');
            INSERT INTO messages (rowid, id, conversation_id, timestamp, kind, system_type)
            VALUES (9, 'm-sys', 'c1', 4, 'system', 'undecryptable');
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    private func insert(_ queue: DatabaseQueue, _ sql: String) throws {
        try queue.write { db in try db.execute(sql: sql) }
    }

    func testAVersion7RowKeepsItsChoicesAndGainsANullUsername() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v7_preferences")
        try queue.write { db in
            try db.execute(sql: """
            UPDATE preferences SET read_receipts = 0, number_visibility = 'everyone', registration_lock = 1
            WHERE id = 1
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM preferences"), 1)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences"))
            XCTAssertEqual(row["read_receipts"] as Bool?, false)
            XCTAssertEqual(row["typing_indicators"] as Bool?, true)
            XCTAssertEqual(row["number_visibility"] as String?, "everyone")
            XCTAssertEqual(row["registration_lock"] as Bool?, true)
            XCTAssertTrue(row.hasColumn("username"))
            XCTAssertNil(row["username"] as String?)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
    }

    func testTheUsernameIsTheOnlyNewColumnAndItIsNullableText() throws {
        // v8's own schema: v9 adds default_timer_seconds (MSGR-5.3-IOS) and find_by_number / discoverability_synced
        // (MSGR-2.9-IOS), pinned by MsgrMigrationV9DisappearingTests and MsgrMigrationV9Tests.
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v8_identity_change")

        let columns = try queue.read { db in try db.columns(in: "preferences") }
        XCTAssertEqual(columns.map(\.name).last, "username")
        XCTAssertEqual(columns.count, 9)
        let username = try XCTUnwrap(columns.last)
        XCTAssertEqual(username.type, "TEXT")
        XCTAssertFalse(username.isNotNull)
    }

    func testAVersionSevenDatabaseRefusesIdentityChanged() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v7_preferences")
        try insert(queue, "INSERT INTO conversations (id, kind) VALUES ('c1', 'direct')")

        XCTAssertThrowsError(try insert(queue, """
        INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
        VALUES ('m', 'c1', 1, 'system', 'identityChanged')
        """))
    }

    func testRowsRowidsAndColumnsSurviveTheRebuild() throws {
        let queue = try upgradedVersion7Database()

        try queue.read { db in
            XCTAssertEqual(
                try String.fetchAll(db, sql: "SELECT id FROM messages ORDER BY timestamp, rowid"),
                ["m-sys", "m-early", "m-late"]
            )
            XCTAssertEqual(try Int64.fetchOne(db, sql: "SELECT rowid FROM messages WHERE id = 'm-late'"), 7)
            let late = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM messages WHERE id = 'm-late'"))
            XCTAssertEqual(late["guid"] as String?, "g7")
            XCTAssertEqual(late["body"] as String?, "second")
            XCTAssertEqual(late["direction"] as String?, "outgoing")
            XCTAssertEqual(late["status"] as String?, "sent")
            XCTAssertEqual(late["quote_text"] as String?, "q")
            XCTAssertEqual(
                try String.fetchOne(db, sql: "SELECT system_type FROM messages WHERE id = 'm-sys'"),
                "undecryptable"
            )
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
            let identifiers = MsgrMigrations.identifiers
            XCTAssertEqual(
                identifiers.firstIndex(of: "v8_identity_change"),
                identifiers.firstIndex(of: "v8_username").map { $0 + 1 },
                "v8_identity_change is the last version-8 migration"
            )
        }
    }

    func testIndexesAndTheBumpTriggerAreRecreatedAndIdentityChangedIsAccepted() throws {
        let queue = try upgradedVersion7Database()

        let schema = try queue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE tbl_name = 'messages' AND type IN ('index', 'trigger')"
            )
        }
        for name in ["messages_conversation_timestamp", "messages_receipt_match", "messages_bump_conversation"] {
            XCTAssertTrue(schema.contains(name), "\(name) was not recreated")
        }
        XCTAssertNil(try queue.read { db in
            try String.fetchOne(db, sql: "SELECT name FROM sqlite_master WHERE name = 'messages_v8'")
        })
        try insert(queue, """
        INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
        VALUES ('m-changed', 'c1', 50, 'system', 'identityChanged')
        """)
        XCTAssertEqual(
            try queue.read { db in try Int64.fetchOne(db, sql: "SELECT last_message_at FROM conversations") },
            50,
            "the bump trigger still fires"
        )
    }

    func testTheConstraintsStillHold() throws {
        let queue = try upgradedVersion7Database()

        XCTAssertThrowsError(try insert(queue, """
        INSERT INTO messages (id, conversation_id, timestamp, kind, system_type) VALUES ('m-x', 'c1', 6, 'system', 'x')
        """), "an unknown system_type is refused")
        XCTAssertThrowsError(try insert(queue, """
        INSERT INTO messages (id, conversation_id, guid, timestamp, kind) VALUES ('d', 'c1', 'g7', 1, 'text')
        """), "guid stays UNIQUE")
        try queue.write { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "DELETE FROM conversations WHERE id = 'c1'")
        }
        XCTAssertEqual(try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM messages") }, 0)
    }
}

/// MSGR-5.5-IOS: `v9_attachments` adds the `attachments` child table to an existing version-8 database (after
/// `v8_identity_change` rebuilt `messages`) without touching earlier rows; deleting a message cascades to its files,
/// and the state CHECK refuses an unknown state. It lives beside the version-8 tests because it upgrades their schema.
final class MsgrMigrationV9AttachmentsTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A version-8 database holding one conversation and one message, migrated to the latest schema.
    private func upgradedVersion8Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v8_identity_change")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c1', 'direct', 'Ada')")
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, body, kind) VALUES ('m1', 'c1', 5, 'hi', 'text')
            """)
        }
        XCTAssertNil(
            try queue.read { db in
                try String.fetchOne(db, sql: "SELECT name FROM sqlite_master WHERE name = 'attachments'")
            },
            "v8 already had an attachments table"
        )
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    private func insertFile(_ db: Database, message: String = "m1", state: String = "pending") throws {
        try db.execute(
            sql: """
            INSERT INTO attachments (message_id, position, content_type, size, view_once, digest, state)
            VALUES (?, 0, 'image/jpeg', 10, 0, x'00', ?)
            """,
            arguments: [message, state]
        )
    }

    func testUpgradingKeepsEarlierRowsAndAddsTheTable() throws {
        let queue = try upgradedVersion8Database()
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm1'"), "hi")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM attachments"), 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
        let identifiers = MsgrMigrations.identifiers
        XCTAssertEqual(
            identifiers.firstIndex(of: "v9_attachments"),
            identifiers.firstIndex(of: "v9_disappearing").map { $0 + 1 },
            "v9_attachments directly follows v9_disappearing"
        )
    }

    func testDeletingAMessageDeletesItsFiles() throws {
        let queue = try upgradedVersion8Database()
        try queue.write { db in try insertFile(db) }
        try queue.write { db in try db.execute(sql: "DELETE FROM messages WHERE id = 'm1'") }
        XCTAssertEqual(try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM attachments") }, 0)
    }

    func testTheChecksRefuseAnUnknownStateAndAnOrphan() throws {
        let queue = try upgradedVersion8Database()
        XCTAssertThrowsError(try queue.write { db in try insertFile(db, state: "downloading") })
        XCTAssertThrowsError(try queue.write { db in try insertFile(db, message: "missing") }, "an orphan file row")
        try queue.write { db in try insertFile(db) }
        XCTAssertThrowsError(try queue.write { db in try insertFile(db) }, "two files at one position")
    }
}
