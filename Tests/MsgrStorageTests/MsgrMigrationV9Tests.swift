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
