import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

final class MsgrMigrationStoriesTests: XCTestCase {
    func testUpgradeFromV20KeepsMessagesSessionsAndPreferences() throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: root).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v20_nicknames")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c', 'direct', 'p', 'Mara');
            INSERT INTO messages (id, conversation_id, timestamp, kind, body, direction)
                VALUES ('m', 'c', 1, 'text', 'keep', 'outgoing');
            INSERT INTO sessions (address, device_id, record) VALUES ('p', 1, X'010203');
            UPDATE preferences SET read_receipts = 0, username = 'mara.42';
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm'"), "keep")
            XCTAssertEqual(try Data.fetchOne(db, sql: "SELECT record FROM sessions"), Data([1, 2, 3]))
            XCTAssertEqual(try Bool.fetchOne(db, sql: "SELECT read_receipts FROM preferences"), false)
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT username FROM preferences"), "mara.42")
            XCTAssertEqual(try Bool.fetchOne(db, sql: "SELECT stories FROM preferences"), true)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM stories"), 0)
        }
        // MSGR-23.6-IOS's v22_story_replies is appended right after it, then MSGR-23.16-IOS's v23_story_lists and
        // MSGR-4.27-IOS's v21_notification_lookup.
        XCTAssertEqual(
            MsgrMigrations.identifiers.suffix(18),
            [
                "v21_stories", "v22_story_replies", "v23_story_lists", "v21_notification_lookup", "v24_own_stories",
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

    func testFreshSchemaHasCompositeKeyExpiryIndexAndSeparateFileAssociations() throws {
        let queue = try DatabaseQueue()
        try MsgrMigrations.migrator.migrate(queue)
        try queue.read { db in
            XCTAssertEqual(try db.primaryKey("stories").columns, ["authorAci", "timestamp"])
            XCTAssertTrue(try db.indexes(on: "stories").contains { $0.columns == ["expiresAt"] })
            XCTAssertEqual(try db.columns(in: "stories").map(\.name), [
                "authorAci", "timestamp", "groupId", "body", "background", "font", "attachmentJSON",
                "caption", "linkURL", "receivedAt", "expiresAt", "viewed",
            ])
            XCTAssertTrue(try db.tableExists("story_files"))
        }
    }
}
