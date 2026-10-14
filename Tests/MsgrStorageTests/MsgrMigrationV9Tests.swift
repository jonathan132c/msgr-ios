import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-5.7-IOS: `v9_interactions_requests`. A version-8 database keeps every conversation and message (rowids,
/// columns, indexes, the bump trigger); v4's `message_request` flag is backfilled into `request_state`; nothing starts
/// blocked; 'droppedContent' becomes a valid system_type; the reactions / edits / pins tables cascade with their
/// message.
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

    /// A version-8 database with an accepted chat, a pending request and three messages, migrated to the latest
    /// schema.
    private func upgradedVersion8Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v8_identity_change")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title, recipient_aci, last_message_at)
            VALUES ('c1', 'direct', 'Ada', 'aaaaaaaa-0000-4000-8000-000000000001', 5);
            INSERT INTO conversations (id, kind, recipient_aci, message_request)
            VALUES ('r1', 'direct', 'bbbbbbbb-0000-4000-8000-000000000002', 1);
            INSERT INTO messages (
                rowid, id, conversation_id, guid, timestamp, body, kind, direction, status, quote_text
            )
            VALUES (7, 'm-late', 'c1', 'g7', 5, 'second', 'text', 'outgoing', 'sent', 'q');
            INSERT INTO messages (rowid, id, conversation_id, guid, timestamp, body, kind, direction)
            VALUES (3, 'm-early', 'c1', 'g3', 5, 'first', 'text', 'incoming');
            INSERT INTO messages (rowid, id, conversation_id, timestamp, kind, system_type)
            VALUES (9, 'm-sys', 'c1', 4, 'system', 'identityChanged');
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    private func insert(_ queue: DatabaseQueue, _ sql: String) throws {
        try queue.write { db in try db.execute(sql: sql) }
    }

    func testTheMessageRequestFlagIsBackfilledIntoRequestStateAndNothingStartsBlocked() throws {
        let queue = try upgradedVersion8Database()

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
        let queue = try upgradedVersion8Database()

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
            XCTAssertEqual(
                try String.fetchOne(db, sql: "SELECT system_type FROM messages WHERE id = 'm-sys'"),
                "identityChanged"
            )
        }
    }

    func testIndexesAndTheTriggerAreRecreatedAndDroppedContentIsAccepted() throws {
        let queue = try upgradedVersion8Database()

        let schema = try queue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE tbl_name = 'messages' AND type IN ('index', 'trigger')"
            )
        }
        for name in ["messages_conversation_timestamp", "messages_receipt_match", "messages_bump_conversation"] {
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
        let queue = try upgradedVersion8Database()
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
            for table in ["reactions", "message_edits", "pins"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)"), 0, table)
            }
        }
    }
}
