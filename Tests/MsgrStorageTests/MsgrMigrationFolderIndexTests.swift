import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-11.50-IOS: `v15_folder_index` indexes `conversations(folder, request_state)` so each folder's chat count — the
/// correlated `count(*)` in `ConversationStore.folderColumnsSQL` that every chat-list snapshot runs once per folder —
/// is an index search, not a scan of every conversation. The planner's own plan is asserted, not just the index's
/// existence; an upgraded database keeps every count; and the migration follows every shipped one.
final class MsgrMigrationFolderIndexTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func migratedQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    /// The pre-change schema has no index on `conversations.folder` (only `conversations_list_order`).
    func testTheFolderIndexExists() throws {
        let queue = try migratedQueue()

        try queue.read { db in
            let sql = try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = 'conversations_folder_count'"
            )
            let definition = try XCTUnwrap(sql, "no conversations_folder_count index")
            XCTAssertTrue(definition.contains("conversations(folder, request_state)"), definition)
        }
    }

    /// The pre-change plan reads `SCAN c` for the count — every conversation, once per folder.
    func testTheFolderCountQueryUsesTheIndex() throws {
        let queue = try migratedQueue()

        let details = try queue.read { db in
            try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN SELECT \(ConversationStore.folderColumnsSQL) FROM folders f"
            ).map { $0["detail"] as String }
        }

        XCTAssertTrue(
            details.contains { $0.contains("USING") && $0.contains("INDEX conversations_folder_count") },
            "the folder count does not use the index: \(details)"
        )
        XCTAssertFalse(
            details.contains { $0.hasPrefix("SCAN c") },
            "the folder count still scans conversations: \(details)"
        )
    }

    func testAnUpgradedDatabaseKeepsEveryFoldersCount() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v13_call_history")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO folders (id, name, position, created_at) VALUES ('fw', 'Work', 0, 1), ('ff', 'Family', 1, 2);
            INSERT INTO conversations (id, kind, recipient_aci, title, folder, request_state) VALUES
                ('c1', 'direct', 'p1', 'A', 'fw', 'accepted'),
                ('c2', 'direct', 'p2', 'B', 'fw', 'accepted'),
                ('c3', 'direct', 'p3', 'C', 'fw', 'pending'),
                ('c4', 'direct', 'p4', 'D', 'ff', 'accepted'),
                ('c5', 'direct', 'p5', 'E', NULL, 'accepted');
            """)
        }
        let before = try queue.read { db in try ConversationStore.fetchFolders(db) }

        try MsgrMigrations.migrator.migrate(queue)

        let after = try queue.read { db in try ConversationStore.fetchFolders(db) }
        XCTAssertEqual(after, before)
        XCTAssertEqual(after.map(\.name), ["Work", "Family"])
        XCTAssertEqual(after.map(\.chatCount), [2, 1], "a message request was counted, or a filed chat was lost")
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-2.15-IOS's v16_profile_versions, then MSGR-7.5-IOS's v16_account_state, then MSGR-2.12-IOS's
        // v16_contact_names, then MSGR-4.19-IOS's v17_onboarding, are appended after it.
        // MSGR-4.21-IOS's v18_extension_notified follows them.
        // MSGR-18.2-IOS's v19_muted follows that, then MSGR-9.4-IOS's v19_backup_last_success.
        // MSGR-18.5-IOS's v20_nicknames follows them all, then MSGR-20.5-IOS's v21_in_app_sounds and MSGR-9.5-IOS's
        // v21_backup_paid_media, then MSGR-23.3-IOS's v21_stories and MSGR-23.6-IOS's v22_story_replies.
        // MSGR-4.27-IOS's v21_notification_lookup is appended after MSGR-23.16-IOS's v23_story_lists.
        // MSGR-23.17-IOS's v24_own_stories follows it.
        // MSGR-19.5-IOS's v25_reaction_notifications follows that.
        // MSGR-29.2-IOS's chat background migrations follow that.
        // MSGR-33.10-IOS's v36_screenshot_policy follows v35_direct_disbands, then MSGR-33.7-IOS's
        // v34_peer_screenshot_flag.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(30)),
            [
                "v13_call_history", "v15_folder_index", "v16_profile_versions", "v16_account_state",
                "v16_contact_names", "v17_onboarding", "v18_extension_notified", "v19_muted",
                "v19_backup_last_success", "v20_nicknames",
                "v21_in_app_sounds", "v21_backup_paid_media", "v21_stories", "v22_story_replies", "v23_story_lists",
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
