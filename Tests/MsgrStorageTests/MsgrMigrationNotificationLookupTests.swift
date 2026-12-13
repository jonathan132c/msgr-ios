import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-4.27-IOS: the extension's fallback starts at the indexed processing-time bound instead of scanning historical
/// messages. Pin the planner's actual access path and upgrade a populated pre-index database without changing data.
final class MsgrMigrationNotificationLookupTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func queue() throws -> DatabaseQueue {
        try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
    }

    func testTheFallbackUsesAnIndexedTimeRangeAndGuidProbes() throws {
        let queue = try queue()
        try MsgrMigrations.migrator.migrate(queue)

        let details = try queue.read { db in
            try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN \(MessageStore.newestUnannouncedIncomingMessageSQL)",
                arguments: [1000]
            ).map { $0["detail"] as String }
        }

        XCTAssertTrue(details.contains {
            $0.contains("SEARCH p") && $0.contains("INDEX processed_envelopes_processed_at")
                && $0.contains("processed_at>")
        }, "the fallback must start at its indexed time bound: \(details)")
        XCTAssertTrue(details.contains {
            $0.contains("SEARCH m") && $0.contains("INDEX") && $0.contains("guid=?")
        }, "each recent envelope must probe the message's unique guid index: \(details)")
        XCTAssertFalse(details.contains {
            $0.hasPrefix("SCAN p") || $0.hasPrefix("SCAN m")
        }, "the fallback still scans historical envelopes or messages: \(details)")
    }

    func testAnUpgradeAddsTheIndexAndPreservesMessagesEnvelopeTimesAndNotificationMarks() throws {
        let queue = try queue()
        try MsgrMigrations.migrator.migrate(queue, upTo: "v23_story_lists")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci) VALUES ('c', 'direct', 'peer');
            INSERT INTO processed_envelopes (guid, processed_at) VALUES ('old', 500), ('first', 2000), ('last', 2000);
            INSERT INTO messages (id, conversation_id, guid, timestamp, body, kind, direction) VALUES
                ('m-old', 'c', 'old', 9000, 'Old', 'text', 'incoming'),
                ('m-first', 'c', 'first', 100, 'First', 'text', 'incoming'),
                ('m-last', 'c', 'last', 50, 'Last', 'text', 'incoming');
            INSERT INTO extension_notified (message_id) VALUES ('m-last');
            """)
        }
        let before = try queue.read { db in try Row.fetchAll(db, sql: "SELECT rowid, * FROM messages ORDER BY rowid") }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT rowid, * FROM messages ORDER BY rowid"), before)
            XCTAssertEqual(
                try Int64.fetchAll(db, sql: "SELECT processed_at FROM processed_envelopes ORDER BY processed_at"),
                [500, 2000, 2000]
            )
            XCTAssertEqual(try String.fetchAll(db, sql: "SELECT message_id FROM extension_notified"), ["m-last"])
            XCTAssertEqual(try String.fetchOne(
                db, sql: MessageStore.newestUnannouncedIncomingMessageSQL, arguments: [1000]
            ), "m-first", "the index must preserve the lookback, tie-break and notified exclusion")
            XCTAssertEqual(
                MsgrMigrations.identifiers.suffix(16),
                [
                    "v23_story_lists", "v21_notification_lookup", "v24_own_stories", "v25_reaction_notifications",
                    "v26_chat_background", "v27_chat_background_revision",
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
}
