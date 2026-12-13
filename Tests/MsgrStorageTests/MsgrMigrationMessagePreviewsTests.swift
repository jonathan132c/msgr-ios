import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-4.10-IOS: `v12_message_previews` adds "Show message text" (`preferences.message_previews`, NOT NULL, default
/// on) to an existing preferences row without touching any other choice, and runs after every shipped migration.
final class MsgrMigrationMessagePreviewsTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUpgradedRowGainsTheColumnOnAndKeepsEveryOtherChoice() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v10_interactions_requests")
        try queue.write { db in
            try db.execute(sql: "UPDATE preferences SET read_receipts = 0, app_lock = 1, username = 'mara.42'")
            XCTAssertFalse(try db.columns(in: "preferences").contains { $0.name == "message_previews" })
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"))
            XCTAssertEqual(row["message_previews"] as Bool?, true)
            XCTAssertEqual(row["read_receipts"] as Bool?, false)
            XCTAssertEqual(row["app_lock"] as Bool?, true)
            XCTAssertEqual(row["username"] as String?, "mara.42")
            let column = try XCTUnwrap(try db.columns(in: "preferences").first { $0.name == "message_previews" })
            XCTAssertTrue(column.isNotNull)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM preferences"), 1)
        }
        // It follows every migration shipped before it; MSGR-9.3-IOS's v13_backups, then MSGR-5.13-IOS's
        // v14_link_previews, then MSGR-8.8-IOS's v13_call_history, then MSGR-11.50-IOS's v15_folder_index, then
        // MSGR-2.15-IOS's v16_profile_versions, then MSGR-7.5-IOS's v16_account_state, then MSGR-2.12-IOS's
        // v16_contact_names, then MSGR-4.19-IOS's v17_onboarding, then MSGR-4.21-IOS's v18_extension_notified, then
        // MSGR-18.2-IOS's v19_muted, then MSGR-9.4-IOS's v19_backup_last_success follow it.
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
            ],
            "it must follow every shipped one"
        )
    }
}
