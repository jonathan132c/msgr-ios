import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-33.15-IOS: `v33_group_wipe` follows every shipped migration and adds the two empty tables the wipe and the
/// disband confirmation use, keeping every existing group.
final class MsgrMigrationGroupWipeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testItFollowsEveryShippedMigration() {
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(6)),
            [
                "v32_group_avatar", "v33_group_wipe", "v34_own_story_videos", "v35_direct_disbands",
                "v36_screenshot_policy", "v34_peer_screenshot_flag",
            ]
        )
    }

    /// Red before the migration exists: `upTo: "v33_group_wipe"` names no migration and the tables are missing.
    func testAnUpgradeKeepsEveryGroupAndAddsTheEmptyWipeTables() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v32_group_avatar")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c', 'group', 'Tenants')")
            try db.execute(sql: "INSERT INTO groups (id, conversation_id, revision) VALUES ('g', 'c', 4)")
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v33_group_wipe")

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT revision FROM groups WHERE id = 'g'"), 4)
            XCTAssertEqual(try db.columns(in: "wiped_groups").map(\.name), ["group_id", "wiped_at"])
            XCTAssertEqual(try db.columns(in: "group_disband_pending").map(\.name), ["group_id", "received_at"])
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM wiped_groups"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM group_disband_pending"), 0)
        }
    }
}
