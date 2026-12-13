import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.16-IOS: `v23_story_lists` adds the custom story lists after every shipped migration — on a fresh install
/// and on a device upgraded from `v22_story_replies`, which keeps every existing row.
final class MsgrMigrationStoryListsTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let tables = ["story_list_members", "story_lists"]

    private func tables(_ db: Database) throws -> [String] {
        try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'story_list%' ORDER BY name"
        )
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-4.27-IOS's v21_notification_lookup is appended right after it, then MSGR-23.17-IOS's v24_own_stories.
        // MSGR-19.5-IOS's v25_reaction_notifications follows that.
        // MSGR-29.2-IOS's chat background migrations follow that.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(17)),
            [
                "v22_story_replies", "v23_story_lists", "v21_notification_lookup", "v24_own_stories",
                "v25_reaction_notifications", "v26_chat_background", "v27_chat_background_revision",
                "v28_chat_background_index",
                "v29_chat_background_photos",
                "v30_pending_shares",
                "v31_pending_shares_conversation",
                "v32_group_avatar",
                "v33_group_wipe",
                "v34_own_story_videos",
                "v35_direct_disbands",
                "v36_screenshot_policy",
                "v34_peer_screenshot_flag",
            ]
        )
    }

    func testAFreshInstallHasTheListTables() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        try database.queue.read { db in
            XCTAssertEqual(try tables(db), Self.tables)
            XCTAssertEqual(try db.columns(in: "story_lists").map(\.name), ["id", "name", "created_at"])
            XCTAssertEqual(try db.columns(in: "story_list_members").map(\.name), ["list_id", "aci"])
        }
    }

    /// Red before the migration exists: `upTo: "v23_story_lists"` names no migration and the tables are missing.
    func testAnUpgradeFromV22KeepsEveryConversationAndAddsEmptyTables() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v22_story_replies")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c1', 'direct', 'peer', 'Mara');
            """)
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v23_story_lists")

        try queue.read { db in
            XCTAssertEqual(try tables(db), Self.tables)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM conversations"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM story_lists"), 0)
        }
    }

    /// The schema refuses a blank name and a member listed twice, and deleting a list deletes its members.
    func testTheSchemaGuardsNamesDuplicatesAndCascades() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        XCTAssertThrowsError(try database.queue.write { db in
            try db.execute(sql: "INSERT INTO story_lists (id, name, created_at) VALUES ('l', '  ', 1)")
        }, "a blank name")
        try database.queue.write { db in
            try db.execute(sql: """
            INSERT INTO story_lists (id, name, created_at) VALUES ('l', 'Close friends', 1);
            INSERT INTO story_list_members (list_id, aci) VALUES ('l', 'a');
            """)
        }
        XCTAssertThrowsError(try database.queue.write { db in
            try db.execute(sql: "INSERT INTO story_list_members (list_id, aci) VALUES ('l', 'a')")
        }, "a member listed twice")
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM story_lists WHERE id = 'l'")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM story_list_members"), 0)
        }
    }
}
