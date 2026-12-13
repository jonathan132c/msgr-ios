import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-2.12-IOS: `v16_contact_names` adds the nullable `peer_profiles.contact_name` (the chosen contact's address-book
/// name, the last display-name fallback). A fresh install and an upgraded v15 database both have it; an upgrade keeps
/// every existing row, reads NULL for it and changes no title; it follows every shipped migration.
final class MsgrMigrationContactNamesTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openQueue() throws -> DatabaseQueue {
        try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
    }

    func testAFreshInstallHasANullableContactNameColumn() throws {
        let queue = try openQueue()
        try MsgrMigrations.migrator.migrate(queue)

        let column = try queue.read { db in try db.columns(in: "peer_profiles").first { $0.name == "contact_name" } }
        let found = try XCTUnwrap(column, "no peer_profiles.contact_name")
        XCTAssertFalse(found.isNotNull)
        XCTAssertEqual(found.type.uppercased(), "TEXT")
    }

    func testAnUpgradeKeepsEveryPeerAndTitleAndReadsNoContactName() throws {
        let queue = try openQueue()
        try MsgrMigrations.migrator.migrate(queue, upTo: "v15_folder_index")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO peer_profiles (aci, name, username) VALUES ('p1', 'Mara', 'mara.42'), ('p2', NULL, NULL);
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES
                ('c1', 'direct', 'p1', 'Mara'), ('c2', 'direct', 'p2', NULL);
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT aci, name, username, contact_name FROM peer_profiles ORDER BY aci"
            )
            XCTAssertEqual(rows.map { $0["aci"] as String }, ["p1", "p2"])
            XCTAssertEqual(rows.map { $0["name"] as String? }, ["Mara", nil])
            XCTAssertEqual(rows.map { $0["username"] as String? }, ["mara.42", nil])
            XCTAssertEqual(rows.map { $0["contact_name"] as String? }, [nil, nil], "the upgrade invented a name")
            let titles = try String?.fetchAll(db, sql: "SELECT title FROM conversations ORDER BY id")
            XCTAssertEqual(titles, ["Mara", nil], "the upgrade changed a title")
        }
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-4.19-IOS's v17_onboarding, then MSGR-4.21-IOS's v18_extension_notified, are appended after it.
        // MSGR-18.2-IOS's v19_muted follows them, then MSGR-9.4-IOS's v19_backup_last_success, then MSGR-18.5-IOS's
        // v20_nicknames, then MSGR-20.5-IOS's v21_in_app_sounds and MSGR-9.5-IOS's v21_backup_paid_media, then
        // MSGR-23.3-IOS's v21_stories, then MSGR-23.6-IOS's v22_story_replies.
        // MSGR-4.27-IOS's v21_notification_lookup is appended after MSGR-23.16-IOS's v23_story_lists.
        // MSGR-23.17-IOS's v24_own_stories follows it.
        // MSGR-19.5-IOS's v25_reaction_notifications follows that.
        // MSGR-29.2-IOS's chat background migrations follow that.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(29)),
            [
                "v15_folder_index", "v16_profile_versions", "v16_account_state", "v16_contact_names", "v17_onboarding",
                "v18_extension_notified", "v19_muted", "v19_backup_last_success", "v20_nicknames",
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
