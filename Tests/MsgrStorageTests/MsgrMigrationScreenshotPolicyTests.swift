import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-33.10-IOS: `v36_screenshot_policy` adds the per-direction requirement columns of `conversations` and the
/// group's `block_screenshotters` without touching an existing row (every conversation and group reads "no
/// requirement"), and runs after every shipped migration.
final class MsgrMigrationScreenshotPolicyTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUpgradedConversationAndGroupGainTheColumnsOffAndKeepTheirRows() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v35_direct_disbands")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c1', 'direct', 'a', 'Mara')
            """)
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c2', 'group', 'Tenants')")
            try db.execute(sql: "INSERT INTO groups (id, conversation_id, revision) VALUES ('g1', 'c2', 3)")
            XCTAssertFalse(try db.columns(in: "conversations").contains { $0.name == "own_screenshot_requirement" })
            XCTAssertFalse(try db.columns(in: "groups").contains { $0.name == "block_screenshotters" })
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let conversation = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM conversations WHERE id = 'c1'"))
            XCTAssertEqual(conversation["title"] as String?, "Mara")
            XCTAssertEqual(conversation["own_screenshot_requirement"] as Bool?, false)
            XCTAssertEqual(conversation["peer_screenshot_requirement"] as Bool?, false)
            XCTAssertNil(conversation["own_screenshot_requirement_at"] as Int64?)
            XCTAssertNil(conversation["peer_screenshot_requirement_at"] as Int64?)
            let group = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM groups WHERE id = 'g1'"))
            XCTAssertEqual(group["block_screenshotters"] as Bool?, false)
            XCTAssertEqual(group["revision"] as Int?, 3, "the upgrade lost the group's revision")
            let notNull = try db.columns(in: "conversations")
                .filter { ["own_screenshot_requirement", "peer_screenshot_requirement"].contains($0.name) }
            XCTAssertEqual(notNull.count, 2)
            XCTAssertTrue(notNull.allSatisfy(\.isNotNull))
        }
    }

    /// MSGR-33.16-IOS appended `v37_screenshot_lock`, then MSGR-33.7-IOS `v38_peer_screenshot_flag`: v36 still follows
    /// v35 directly and is followed only by them.
    func testItFollowsDirectDisbandsAndIsFollowedByTheLockMigration() throws {
        let identifiers = MsgrMigrations.identifiers
        let index = try XCTUnwrap(identifiers.firstIndex(of: "v36_screenshot_policy"))
        XCTAssertEqual(identifiers[index - 1], "v35_direct_disbands")
        XCTAssertEqual(
            Array(identifiers.suffix(from: index)),
            ["v36_screenshot_policy", "v37_screenshot_lock", "v38_peer_screenshot_flag"]
        )
    }
}
