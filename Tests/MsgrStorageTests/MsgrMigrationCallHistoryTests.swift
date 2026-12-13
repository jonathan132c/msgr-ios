import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-8.8-IOS: `v13_call_history` rebuilds `messages` to allow the missed-call system rows (every row, rowid, index
/// and the bump trigger kept, the referencing tables intact) and adds `call_history` — keyed on `call_id`, with no
/// column that could hold an SDP, an ICE candidate or key material — after every shipped migration.
final class MsgrMigrationCallHistoryTests: XCTestCase {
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
        try MsgrMigrations.migrator.migrate(queue, upTo: "v12_message_previews")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c1', 'direct', 'peer', 'Mara');
            INSERT INTO messages (id, conversation_id, timestamp, body, kind, direction, edited_at)
                VALUES ('m1', 'c1', 1000, 'hello', 'text', 'incoming', 1500);
            INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
                VALUES ('m2', 'c1', 2000, 'system', 'droppedContent');
            INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES ('m1', 'peer', '❤️', 1100);
            INSERT INTO pins (message_id, conversation_id, pinned_at) VALUES ('m1', 'c1', 1200);
            """)
        }
        return queue
    }

    func testTheUpgradeKeepsEveryMessageRowidReactionAndPin() throws {
        let queue = try upgradedQueue()
        // The v12 columns by name: MSGR-23.6-IOS's v22_story_replies later appends its own (NULL) story columns.
        let columns = try queue.read { db in try db.columns(in: "messages").map(\.name) }.joined(separator: ", ")
        let before = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT rowid, \(columns) FROM messages ORDER BY rowid")
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try Row.fetchAll(db, sql: "SELECT rowid, \(columns) FROM messages ORDER BY rowid"), before)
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

    func testTheBumpTriggerSurvivesTheRebuild() throws {
        let queue = try upgradedQueue()
        try MsgrMigrations.migrator.migrate(queue)

        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
                VALUES ('m3', 'c1', 9000, 'system', 'missedVoiceCall')
            """)
            let bumped = try Int64.fetchOne(db, sql: "SELECT last_message_at FROM conversations WHERE id = 'c1'")
            XCTAssertEqual(bumped, 9000)
        }
    }

    func testTheSystemTypeCheckAllowsBothMissedKindsAndStillRefusesAnUnknownOne() throws {
        let queue = try upgradedQueue()
        try MsgrMigrations.migrator.migrate(queue)

        try queue.write { db in
            for (id, type) in [("v", "missedVoiceCall"), ("w", "missedVideoCall")] {
                try db.execute(
                    sql: """
                    INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
                        VALUES (?, 'c1', 1, 'system', ?)
                    """,
                    arguments: [id, type]
                )
            }
        }
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, kind, system_type)
                VALUES ('x', 'c1', 1, 'system', 'missedCall')
            """)
        })
    }

    /// The pre-change code has no such table ("no such table: call_history") — the ticket's runnable red.
    func testCallHistoryHoldsOnlyCallMetadataKeyedOnTheCallId() throws {
        let queue = try upgradedQueue()
        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let columns = try db.columns(in: "call_history").map(\.name)
            XCTAssertEqual(columns, [
                "call_id", "peer_aci", "conversation_id", "direction", "video", "started_at", "connected_at",
                "ended_at", "outcome", "message_id",
            ])
            XCTAssertFalse(
                columns.contains { column in
                    ["sdp", "ice", "candidate", "key"].contains { marker in column.contains(marker) }
                },
                "a column could hold SDP, ICE or key material"
            )
            XCTAssertEqual(try db.primaryKey("call_history").columns, ["call_id"])
        }
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO call_history (call_id, peer_aci, conversation_id, direction, video, started_at, outcome)
                VALUES ('call', 'peer', 'c1', 'incoming', 0, 1, 'missed')
            """)
        }
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO call_history (call_id, peer_aci, conversation_id, direction, video, started_at, outcome)
                VALUES ('call', 'peer', 'c1', 'incoming', 0, 1, 'missed')
            """)
        }, "a second row for the same callId")
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO call_history (call_id, peer_aci, conversation_id, direction, video, started_at, outcome)
                VALUES ('other', 'peer', 'c1', 'incoming', 0, 1, 'ringing')
            """)
        }, "an unknown outcome")
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-11.50-IOS's v15_folder_index, then MSGR-2.15-IOS's v16_profile_versions, then MSGR-7.5-IOS's
        // v16_account_state, then MSGR-2.12-IOS's v16_contact_names, then MSGR-4.19-IOS's v17_onboarding, are
        // appended after it, then MSGR-4.21-IOS's v18_extension_notified, MSGR-18.2-IOS's v19_muted and MSGR-9.4-IOS's
        // v19_backup_last_success.
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(33)),
            [
                "v12_message_previews", "v13_backups", "v14_link_previews", "v13_call_history", "v15_folder_index",
                "v16_profile_versions", "v16_account_state", "v16_contact_names", "v17_onboarding",
                "v18_extension_notified", "v19_muted", "v19_backup_last_success", "v20_nicknames",
                "v21_in_app_sounds",
                "v21_backup_paid_media", "v21_stories", "v22_story_replies", "v23_story_lists",
                "v21_notification_lookup", "v24_own_stories", "v25_reaction_notifications", "v26_chat_background",
                "v27_chat_background_revision",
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
