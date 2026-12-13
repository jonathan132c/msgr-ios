import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-9.3-IOS: `v13_backups` adds the tier intent and the backup state to the one preferences row; only
/// `writeBackupSetup` writes them, a Privacy `write` never resets them, and the columns refuse anything but the
/// contract's values.
final class BackupSetupStoreTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func open() throws -> MsgrDatabase {
        let root = try XCTUnwrap(directory)
        return try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
    }

    func testV13PrecedesV14AndStartsBackupsOffWithNoTier() throws {
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(32)),
            [
                "v13_backups", "v14_link_previews", "v13_call_history", "v15_folder_index", "v16_profile_versions",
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
        let database = try open()
        let applied = try database.queue.read { db in try MsgrMigrations.migrator.appliedIdentifiers(db) }
        XCTAssertTrue(applied.contains("v13_backups"))
        XCTAssertEqual(
            try PreferencesStore(database: database).readBackupSetup(),
            StoredBackupSetup(state: .off, tierIntent: nil)
        )
    }

    func testASetupRoundTripsAndSurvivesAPrivacyWrite() throws {
        let database = try open()
        let store = PreferencesStore(database: database)
        try store.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid))
        XCTAssertEqual(try store.readBackupSetup(), StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid))

        var preferences = try store.read()
        preferences.readReceipts.toggle()
        try store.write(preferences)
        XCTAssertEqual(
            try store.readBackupSetup(),
            StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid),
            "a Privacy switch never resets the backup state"
        )

        try store.writeBackupSetup(StoredBackupSetup(state: .off, tierIntent: .free))
        XCTAssertEqual(try store.readBackupSetup(), StoredBackupSetup(state: .off, tierIntent: .free))
    }

    func testIntentNeverActivatesAProviderAndConfirmedTierSurvivesPrivacyWrites() throws {
        let database = try open()
        let store = PreferencesStore(database: database)
        for tier in BackupTier.allCases {
            try store.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: tier))
            XCTAssertNil(try store.readBackupSetup().activeTier)
        }
        let confirmed = StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid, activeTier: .free)
        try store.writeBackupSetup(confirmed)
        try store.write(store.read())
        XCTAssertEqual(try store.readBackupSetup(), confirmed)
    }

    func testTheColumnsRefuseAnythingButTheContractsValues() throws {
        let database = try open()
        XCTAssertThrowsError(try database.queue.write { db in
            try db.execute(sql: "UPDATE preferences SET backup_state = 'done' WHERE id = 1")
        })
        XCTAssertThrowsError(try database.queue.write { db in
            try db.execute(sql: "UPDATE preferences SET backup_tier_intent = 'gold' WHERE id = 1")
        })
        let columns = try database.queue.read { db in try db.columns(in: "preferences").map(\.name) }
        XCTAssertTrue(columns.contains("backup_state"))
        XCTAssertTrue(columns.contains("backup_tier_intent"))
        XCTAssertFalse(columns.contains { $0.contains("recovery") || $0.contains("key") && $0.contains("backup") })
    }

    func testAMissingRowReadsAsCorruptAndRefusesTheWrite() throws {
        let database = try open()
        try database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }
        let store = PreferencesStore(database: database)
        XCTAssertThrowsError(try store.readBackupSetup()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
        XCTAssertThrowsError(try store.writeBackupSetup(StoredBackupSetup(
            state: .pendingFirstBackup,
            tierIntent: .free
        )))
    }
}
