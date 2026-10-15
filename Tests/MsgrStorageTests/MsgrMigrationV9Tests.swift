import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-5.3-IOS: `v9_disappearing` adds the sender's per-message timer (`expire_timer_seconds`, nullable), the backup
/// flag (`exclude_from_backup`, default 0) and the new-chat default timer (`preferences.default_timer_seconds`,
/// default 0 = Off) without touching existing rows.
final class MsgrMigrationV9Tests: XCTestCase {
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
        XCTAssertEqual(preferenceColumns.map(\.name).last, "default_timer_seconds")
        XCTAssertEqual(preferenceColumns.count, 10)
        XCTAssertTrue(try XCTUnwrap(preferenceColumns.last).isNotNull)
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

/// MSGR-5.7-IOS: `v10_interactions_requests`. A version-9 database keeps every conversation and message (rowids,
/// columns — v9's timer columns included —, indexes, the bump trigger); v4's `message_request` flag is backfilled into
/// `request_state`; nothing starts blocked; 'droppedContent' becomes a valid system_type; the reactions / edits / pins
/// tables cascade with their message.
final class MsgrMigrationV10Tests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A version-9 database with an accepted chat, a pending request and three messages (one carrying v9's timer
    /// columns and a v9_attachments file row), migrated to the latest schema.
    private func upgradedVersion9Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v9_attachments")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title, recipient_aci, last_message_at)
            VALUES ('c1', 'direct', 'Ada', 'aaaaaaaa-0000-4000-8000-000000000001', 5);
            INSERT INTO conversations (id, kind, recipient_aci, message_request)
            VALUES ('r1', 'direct', 'bbbbbbbb-0000-4000-8000-000000000002', 1);
            INSERT INTO messages (
                rowid, id, conversation_id, guid, timestamp, body, kind, direction, status, quote_text,
                expires_at, expire_timer_seconds, exclude_from_backup
            )
            VALUES (7, 'm-late', 'c1', 'g7', 5, 'second', 'text', 'outgoing', 'sent', 'q', 99, 30, 1);
            INSERT INTO messages (rowid, id, conversation_id, guid, timestamp, body, kind, direction)
            VALUES (3, 'm-early', 'c1', 'g3', 5, 'first', 'text', 'incoming');
            INSERT INTO messages (rowid, id, conversation_id, timestamp, kind, system_type)
            VALUES (9, 'm-sys', 'c1', 4, 'system', 'identityChanged');
            INSERT INTO attachments (message_id, position, content_type, size, view_once, digest, state)
            VALUES ('m-late', 0, 'image/jpeg', 10, 0, x'00', 'pending');
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    private func insert(_ queue: DatabaseQueue, _ sql: String) throws {
        try queue.write { db in try db.execute(sql: sql) }
    }

    func testTheMessageRequestFlagIsBackfilledIntoRequestStateAndNothingStartsBlocked() throws {
        let queue = try upgradedVersion9Database()

        try queue.read { db in
            XCTAssertEqual(
                try String.fetchOne(db, sql: "SELECT request_state FROM conversations WHERE id = 'c1'"),
                "accepted"
            )
            XCTAssertEqual(
                try String.fetchOne(db, sql: "SELECT request_state FROM conversations WHERE id = 'r1'"),
                "pending"
            )
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM conversations WHERE blocked != 0"), 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
        XCTAssertThrowsError(
            try insert(queue, "UPDATE conversations SET request_state = 'blocked' WHERE id = 'c1'"),
            "request_state accepts only pending / accepted"
        )
    }

    func testRowsRowidsAndColumnsSurviveTheRebuildAndNothingReadsEdited() throws {
        let queue = try upgradedVersion9Database()

        try queue.read { db in
            XCTAssertEqual(
                try String.fetchAll(db, sql: "SELECT id FROM messages ORDER BY timestamp, rowid"),
                ["m-sys", "m-early", "m-late"]
            )
            XCTAssertEqual(try Int64.fetchOne(db, sql: "SELECT rowid FROM messages WHERE id = 'm-late'"), 7)
            let late = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM messages WHERE id = 'm-late'"))
            XCTAssertEqual(late["guid"] as String?, "g7")
            XCTAssertEqual(late["body"] as String?, "second")
            XCTAssertEqual(late["status"] as String?, "sent")
            XCTAssertEqual(late["quote_text"] as String?, "q")
            XCTAssertNil(late["edited_at"] as Int64?)
            XCTAssertEqual(late["expires_at"] as Int64?, 99)
            XCTAssertEqual(late["expire_timer_seconds"] as Int?, 30)
            XCTAssertEqual(late["exclude_from_backup"] as Int?, 1)
            XCTAssertEqual(
                try String.fetchOne(db, sql: "SELECT system_type FROM messages WHERE id = 'm-sys'"),
                "identityChanged"
            )
            XCTAssertEqual(
                try String.fetchAll(db, sql: "SELECT message_id FROM attachments"),
                ["m-late"],
                "v9_attachments rows survive the messages rebuild"
            )
        }
    }

    func testIndexesAndTheTriggerAreRecreatedAndDroppedContentIsAccepted() throws {
        let queue = try upgradedVersion9Database()

        let schema = try queue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE tbl_name = 'messages' AND type IN ('index', 'trigger')"
            )
        }
        for name in [
            "messages_conversation_timestamp",
            "messages_receipt_match",
            "messages_expires_at",
            "messages_bump_conversation",
        ] {
            XCTAssertTrue(schema.contains(name), "\(name) was not recreated")
        }
        try insert(queue, """
        INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
        VALUES ('m-dropped', 'c1', 50, 'system', 'droppedContent')
        """)
        XCTAssertEqual(
            try queue.read { db in
                try Int64.fetchOne(db, sql: "SELECT last_message_at FROM conversations WHERE id = 'c1'")
            },
            50,
            "the bump trigger still fires"
        )
        XCTAssertThrowsError(try insert(queue, """
        INSERT INTO messages (id, conversation_id, timestamp, kind, system_type) VALUES ('m-x', 'c1', 6, 'system', 'x')
        """), "an unknown system_type is still refused")
    }

    func testReactionsEditsAndPinsCascadeWithTheirMessage() throws {
        let queue = try upgradedVersion9Database()
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES ('m-early', 's', '👍', 1);
            INSERT INTO message_edits (message_id, old_body, edited_at) VALUES ('m-late', 'old', 2);
            INSERT INTO pins (message_id, conversation_id, pinned_at) VALUES ('m-early', 'c1', 3);
            """)
        }
        XCTAssertThrowsError(
            try insert(
                queue,
                "INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES ('m-early', 's', '❤️', 4)"
            ),
            "one reaction per (message, sender)"
        )

        try queue.write { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "DELETE FROM messages WHERE conversation_id = 'c1'")
        }

        try queue.read { db in
            for table in ["reactions", "message_edits", "pins", "attachments"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)"), 0, table)
            }
        }
    }
}
