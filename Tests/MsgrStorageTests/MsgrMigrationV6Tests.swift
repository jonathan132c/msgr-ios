import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-4.7-IOS: `v6_undecryptable` rebuilds `messages` to widen the system_type CHECK. A version-5 database keeps
/// every
/// row, its rowid (the timestamp tie-break) and every column; the v2/v4/v5 indexes and the bump trigger are recreated;
/// the cascade from conversations and the guid UNIQUE still hold; 'undecryptable' is accepted, anything else refused.
final class MsgrMigrationV6Tests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A version-5 database holding three messages inserted out of rowid order (two share a timestamp), migrated to the
    /// latest schema.
    private func upgradedVersion5Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v5_conversation")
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
            VALUES (9, 'm-sys', 'c1', 4, 'system', 'unsupported');
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    private func insert(_ queue: DatabaseQueue, _ sql: String) throws {
        try queue.write { db in try db.execute(sql: sql) }
    }

    func testRowsRowidsAndColumnsSurviveTheRebuild() throws {
        let queue = try upgradedVersion5Database()

        try queue.read { db in
            XCTAssertEqual(
                try String.fetchAll(db, sql: "SELECT id FROM messages ORDER BY timestamp, rowid"),
                ["m-sys", "m-early", "m-late"],
                "rowids (the tie-break) survive the rebuild"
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
                "unsupported"
            )
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
    }

    func testIndexesAndTheBumpTriggerAreRecreated() throws {
        let queue = try upgradedVersion5Database()

        let schema = try queue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE tbl_name = 'messages' AND type IN ('index', 'trigger')"
            )
        }
        for name in ["messages_conversation_timestamp", "messages_receipt_match", "messages_bump_conversation"] {
            XCTAssertTrue(schema.contains(name), "\(name) was not recreated")
        }
        XCTAssertNil(
            try queue.read { db in
                try String.fetchOne(db, sql: "SELECT name FROM sqlite_master WHERE name = 'messages_v6'")
            },
            "the rebuild table was renamed"
        )
        try insert(queue, """
        INSERT INTO messages (id, conversation_id, guid, timestamp, kind, system_type)
        VALUES ('m-undecryptable', 'c1', 'g-u', 50, 'system', 'undecryptable')
        """)
        XCTAssertEqual(
            try queue.read { db in try Int64.fetchOne(db, sql: "SELECT last_message_at FROM conversations") },
            50,
            "the bump trigger still fires"
        )
    }

    func testTheConstraintsStillHold() throws {
        let queue = try upgradedVersion5Database()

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
        XCTAssertEqual(
            try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM messages") },
            0,
            "ON DELETE CASCADE survives the rebuild"
        )
    }
}
