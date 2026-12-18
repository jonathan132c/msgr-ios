import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS: `v37_screenshot_lock` adds the per-device lock reports and the last-sent state without touching an
/// existing row, keys them as the contract needs (one row per chat and peer device; one per chat) and cascades them
/// with their conversation.
final class MsgrMigrationScreenshotLockTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func upgradedQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v36_screenshot_policy")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c1', 'direct', 'a', 'Mara')
            """)
            XCTAssertFalse(try db.tableExists("screenshot_lock_reports"))
            XCTAssertFalse(try db.tableExists("screenshot_lock_sent"))
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    func testAnUpgradedDatabaseKeepsItsConversationsAndGainsTheTablesEmpty() throws {
        let queue = try upgradedQueue()

        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = 'c1'"), "Mara")
            XCTAssertEqual(try db.primaryKey("screenshot_lock_reports").columns, ["conversation_id", "device_id"])
            XCTAssertEqual(try db.primaryKey("screenshot_lock_sent").columns, ["conversation_id"])
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM screenshot_lock_reports"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM screenshot_lock_sent"), 0)
        }
    }

    func testBothTablesCascadeWithTheirConversation() throws {
        let queue = try upgradedQueue()
        try queue.write { db in
            try db.execute(sql: "INSERT INTO screenshot_lock_reports VALUES ('c1', 1, 1, 10)")
            try db.execute(sql: "INSERT INTO screenshot_lock_reports VALUES ('c1', 2, 0, 11)")
            try db.execute(sql: "INSERT INTO screenshot_lock_sent VALUES ('c1', 1, 12)")
            // One report per chat and device: a duplicate key is refused.
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO screenshot_lock_reports VALUES ('c1', 1, 0, 99)"))
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO screenshot_lock_sent VALUES ('c1', 0, 99)"))
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO screenshot_lock_reports VALUES ('nope', 1, 1, 1)"))

            try db.execute(sql: "DELETE FROM conversations WHERE id = 'c1'")

            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM screenshot_lock_reports"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM screenshot_lock_sent"), 0)
        }
    }

    func testItFollowsV36AndPrecedesLaterMigrations() throws {
        let identifiers = MsgrMigrations.identifiers
        let index = try XCTUnwrap(identifiers.firstIndex(of: "v37_screenshot_lock"))
        XCTAssertEqual(identifiers[index - 1], "v36_screenshot_policy")
    }
}
