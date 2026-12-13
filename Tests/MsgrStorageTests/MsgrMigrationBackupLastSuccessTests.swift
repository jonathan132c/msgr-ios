import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-9.4-IOS: `v19_backup_last_success` adds `preferences.backup_last_success_at` after every shipped migration;
/// a database at the previous head upgrades with its backup setup intact and no success recorded; only
/// `recordBackupSuccess` writes it — together with On, and never for a backup that is Off.
final class MsgrMigrationBackupLastSuccessTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAPreviousHeadDatabaseUpgradesKeepingItsSetupWithNoSuccessRecorded() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v18_extension_notified")
        try queue.write { db in
            XCTAssertFalse(try db.columns(in: "preferences").contains { $0.name == "backup_last_success_at" })
            try db.execute(
                sql: "UPDATE preferences SET backup_state = 'pendingFirstBackup', backup_tier_intent = 'free'"
            )
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let column = try XCTUnwrap(try db.columns(in: "preferences").first { $0.name == "backup_last_success_at" })
            XCTAssertEqual(column.type, "INTEGER")
            XCTAssertFalse(column.isNotNull)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"))
            XCTAssertEqual(row["backup_state"] as String?, "pendingFirstBackup")
            XCTAssertEqual(row["backup_tier_intent"] as String?, "free")
            XCTAssertNil(row["backup_last_success_at"] as Int64?)
        }
        // MSGR-18.5-IOS's v20_nicknames is appended right after it, then MSGR-20.5-IOS's v21_in_app_sounds and
        // MSGR-9.5-IOS's v21_backup_paid_media, then MSGR-23.3-IOS's v21_stories and MSGR-23.6-IOS's
        // v22_story_replies, then MSGR-4.27-IOS's v21_notification_lookup.
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(22)),
            [
                "v19_backup_last_success", "v20_nicknames", "v21_in_app_sounds", "v21_backup_paid_media",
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

    func testRecordingASuccessMovesToOnWithItsTimeInOneWrite() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: Fixture.registeredKeychain()
        )
        let store = PreferencesStore(database: database)
        XCTAssertNil(try store.readBackupLastSuccess())
        try store.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .free))

        try store.recordBackupSuccess(at: 1_760_000_000_123)

        XCTAssertEqual(try store.readBackupLastSuccess(), 1_760_000_000_123)
        XCTAssertEqual(try store.readBackupSetup(), StoredBackupSetup(state: .on, tierIntent: .free))
        try store.recordBackupSuccess(at: 1_760_000_100_000)
        XCTAssertEqual(try store.readBackupLastSuccess(), 1_760_000_100_000)
    }

    func testAnOffBackupIsNeverRecordedAsSuccessful() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: Fixture.registeredKeychain()
        )
        let store = PreferencesStore(database: database)

        XCTAssertThrowsError(try store.recordBackupSuccess(at: 1)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }

        XCTAssertNil(try store.readBackupLastSuccess())
        XCTAssertEqual(try store.readBackupSetup(), StoredBackupSetup(state: .off, tierIntent: nil))
    }
}
