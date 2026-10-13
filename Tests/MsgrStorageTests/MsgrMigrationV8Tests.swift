import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: `v8_attachments` adds the `attachments` child table to an existing database without touching earlier
/// rows; deleting a message cascades to its files, and the state CHECK refuses an unknown state.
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

    /// A version-7 database holding one conversation and one message, migrated to the latest schema.
    private func upgradedVersion7Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v7_preferences")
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
            "v7 already had an attachments table"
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
        let queue = try upgradedVersion7Database()
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm1'"), "hi")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM attachments"), 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v8_attachments")
    }

    func testDeletingAMessageDeletesItsFiles() throws {
        let queue = try upgradedVersion7Database()
        try queue.write { db in try insertFile(db) }
        try queue.write { db in try db.execute(sql: "DELETE FROM messages WHERE id = 'm1'") }
        XCTAssertEqual(try queue.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM attachments") }, 0)
    }

    func testTheChecksRefuseAnUnknownStateAndAnOrphan() throws {
        let queue = try upgradedVersion7Database()
        XCTAssertThrowsError(try queue.write { db in try insertFile(db, state: "downloading") })
        XCTAssertThrowsError(try queue.write { db in try insertFile(db, message: "missing") }, "an orphan file row")
        try queue.write { db in try insertFile(db) }
        XCTAssertThrowsError(try queue.write { db in try insertFile(db) }, "two files at one position")
    }
}
