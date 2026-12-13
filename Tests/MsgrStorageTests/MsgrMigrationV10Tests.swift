import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-6.3-IOS: `v10_groups` adds the `groups` and `group_members` tables without touching existing rows; group
/// system rows reuse the body-carrying `system` row, so `messages` keeps its v8 CHECKs (no rebuild).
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

    private func upgradedVersion9Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v9_disappearing")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title) VALUES ('c1', 'direct', 'Ada');
            INSERT INTO messages (id, conversation_id, guid, timestamp, body, kind, direction)
            VALUES ('m1', 'c1', 'g1', 5, 'hello', 'text', 'incoming');
            INSERT INTO sender_keys (sender, device_id, distribution_id, record) VALUES ('a', 1, 'D', x'01');
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    func testExistingRowsSurviveAndV11FollowsV10() throws {
        let queue = try upgradedVersion9Database()
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm1'"), "hello")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sender_keys"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM groups"), 0)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
        XCTAssertEqual(
            MsgrMigrations.identifiers.firstIndex(of: "v11_group_confirmation"),
            MsgrMigrations.identifiers.firstIndex(of: "v10_groups").map { $0 + 1 }
        )
    }

    /// `v11_group_confirmation`: a group stored before it is confirmed; only a placeholder is saved unconfirmed.
    func testV11MarksExistingGroupsConfirmed() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v10_groups")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('g', 'group', 'Tenants Union')")
            try db.execute(sql: "INSERT INTO groups (id, conversation_id) VALUES ('gid', 'g')")
        }
        try MsgrMigrations.migrator.migrate(queue)
        let confirmed = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT server_confirmed FROM groups WHERE id = 'gid'")
        }
        XCTAssertEqual(confirmed, 1)
    }

    func testTheGroupTablesAndTheirChecks() throws {
        let queue = try upgradedVersion9Database()
        let groupColumns = try queue.read { db in try db.columns(in: "groups").map(\.name) }
        XCTAssertEqual(groupColumns, [
            "id", "conversation_id", "group_key", "revision", "description", "avatar_attachment_id", "add_members",
            "send_messages", "edit_info", "pin_messages", "invite_link_id", "invite_link_approval", "membership",
            "sender_key_distributed", "server_confirmed",
            // MSGR-6.16-IOS (v32_group_avatar): the group photo's token; the bytes live in `group_avatars`.
            "avatar_loaded_id",
            // MSGR-33.10-IOS (v36_screenshot_policy): the admins' screenshot requirement.
            "block_screenshotters",
        ])
        let memberColumns = try queue.read { db in try db.columns(in: "group_members").map(\.name) }
        XCTAssertEqual(memberColumns, ["group_id", "aci", "member_id", "role", "position", "display_name", "label"])

        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('g', 'group', 'Tenants Union')")
            try db.execute(sql: "INSERT INTO groups (id, conversation_id) VALUES ('gid', 'g')")
            XCTAssertThrowsError(try db.execute(sql: "UPDATE groups SET add_members = 'everyone'"))
            XCTAssertThrowsError(try db.execute(sql: "UPDATE groups SET membership = 'banned'"))
            XCTAssertThrowsError(try db.execute(sql: """
            INSERT INTO group_members (group_id, aci, member_id, role, position) VALUES ('gid', 'a', 'm', 'owner', 0)
            """))
            // Deleting the conversation takes the group and its roster with it.
            try db.execute(sql: """
            INSERT INTO group_members (group_id, aci, member_id, role, position) VALUES ('gid', 'a', 'm', 'admin', 0)
            """)
            try db.execute(sql: "DELETE FROM conversations WHERE id = 'g'")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM groups"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM group_members"), 0)
        }
    }
}
