import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-23.6-IOS: `v22_story_replies` rebuilds `messages` to allow the Story reaction system row and adds the five
/// nullable story columns, after every shipped migration — every existing row, rowid, index, the bump trigger and the
/// referencing tables kept, the new columns NULL on every old row.
final class MsgrMigrationStoryReplyTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let storyColumns = [
        "story_author_aci", "story_timestamp", "story_kind", "story_excerpt", "story_expires_at",
    ]

    /// A device at `v21_stories` with a text, a missed-call row, a reaction and a pin.
    private func upgradedQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v21_stories")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c1', 'direct', 'peer', 'Mara');
            INSERT INTO messages (id, conversation_id, timestamp, body, kind, direction, edited_at)
                VALUES ('m1', 'c1', 1000, 'hello', 'text', 'incoming', 1500);
            INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
                VALUES ('m2', 'c1', 2000, 'system', 'missedVoiceCall');
            INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES ('m1', 'peer', '❤️', 1100);
            INSERT INTO pins (message_id, conversation_id, pinned_at) VALUES ('m1', 'c1', 1200);
            """)
        }
        return queue
    }

    /// Red before the migration exists: `upTo: "v22_story_replies"` names no migration and the columns are missing.
    func testTheUpgradeKeepsEveryRowAndAddsNullStoryColumns() throws {
        let queue = try upgradedQueue()
        let columns = try queue.read { db in try db.columns(in: "messages").map(\.name) }.joined(separator: ", ")
        let before = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT rowid, \(columns) FROM messages ORDER BY rowid")
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v22_story_replies")

        try queue.read { db in
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT rowid, \(columns) FROM messages ORDER BY rowid"), before)
            let names = try db.columns(in: "messages").map(\.name)
            XCTAssertEqual(Array(names.suffix(5)), Self.storyColumns)
            for column in Self.storyColumns {
                XCTAssertEqual(
                    try Int.fetchOne(db, sql: "SELECT count(*) FROM messages WHERE \(column) IS NOT NULL"), 0, column
                )
            }
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM reactions"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM pins"), 1)
            let indexes = try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'messages' ORDER BY name"
            ).filter { !$0.hasPrefix("sqlite_autoindex") }
            XCTAssertEqual(indexes, [
                "messages_conversation_timestamp", "messages_expires_at", "messages_receipt_match",
            ])
            XCTAssertEqual(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").count, 0)
        }
    }

    func testTheChecksAllowAStoryReactionAndRefuseAnUnknownTypeOrKind() throws {
        let queue = try upgradedQueue()
        try MsgrMigrations.migrator.migrate(queue)

        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, body, kind, system_type, story_author_aci,
                                  story_timestamp, story_kind, story_excerpt, story_expires_at)
                VALUES ('s', 'c1', 9000, '❤️', 'system', 'storyReaction', 'peer', 1, 'text', 'Seedlings', 86400001)
            """)
            XCTAssertEqual(
                try Int64.fetchOne(db, sql: "SELECT last_message_at FROM conversations WHERE id = 'c1'"), 9000,
                "the bump trigger survived the rebuild"
            )
        }
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
                VALUES ('x', 'c1', 1, 'system', 'storyReply')
            """)
        }, "an unknown system type")
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, story_kind)
                VALUES ('y', 'c1', 1, 'text', 'audio')
            """)
        }, "an unknown story kind")
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-23.16-IOS's v23_story_lists is appended right after it, then MSGR-4.27-IOS's v21_notification_lookup.
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(18)),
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
}
