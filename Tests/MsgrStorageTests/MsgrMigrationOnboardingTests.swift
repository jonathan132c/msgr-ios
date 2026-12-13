import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-4.19-IOS: `v17_onboarding` adds `preferences.onboarding_complete` (NOT NULL, default 0) to the existing row
/// without touching any other choice (in particular the confirmed username), and runs after every shipped migration.
final class MsgrMigrationOnboardingTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUpgradedRowGainsTheFlagOffAndKeepsItsUsername() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v16_contact_names")
        try queue.write { db in
            try db.execute(sql: "UPDATE preferences SET read_receipts = 0, username = 'mara.42'")
            XCTAssertFalse(try db.columns(in: "preferences").contains { $0.name == "onboarding_complete" })
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"))
            XCTAssertEqual(row["onboarding_complete"] as Bool?, false, "an upgrade must not mark onboarding done")
            XCTAssertEqual(row["username"] as String?, "mara.42", "the upgrade lost the username")
            XCTAssertEqual(row["read_receipts"] as Bool?, false)
            let column = try XCTUnwrap(try db.columns(in: "preferences").first { $0.name == "onboarding_complete" })
            XCTAssertTrue(column.isNotNull)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM preferences"), 1)
        }
    }

    func testAFreshInstallStartsWithOnboardingPending() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue)

        let flag = try queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT onboarding_complete FROM preferences WHERE id = 1")
        }
        XCTAssertEqual(flag, false)
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-4.21-IOS's v18_extension_notified, then MSGR-18.2-IOS's v19_muted, then MSGR-9.4-IOS's
        // v19_backup_last_success, then MSGR-18.5-IOS's v20_nicknames, then MSGR-20.5-IOS's v21_in_app_sounds and
        // MSGR-9.5-IOS's v21_backup_paid_media, then MSGR-23.3-IOS's v21_stories and MSGR-23.6-IOS's
        // v22_story_replies, are appended after it.
        // MSGR-4.27-IOS's v21_notification_lookup is appended after MSGR-23.16-IOS's v23_story_lists.
        // MSGR-23.17-IOS's v24_own_stories follows it.
        // MSGR-19.5-IOS's v25_reaction_notifications follows that.
        // MSGR-29.2-IOS's chat background migrations follow that.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(27)),
            [
                "v16_account_state", "v16_contact_names", "v17_onboarding", "v18_extension_notified", "v19_muted",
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
