import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-20.5-IOS: `v21_in_app_sounds` adds `preferences.in_app_sounds` (NOT NULL, default on) after every shipped
/// migration; a database at the previous head upgrades with its preferences intact and the cues on; only
/// `readInAppSounds` / `writeInAppSounds` touch it — a Privacy `write` never puts back a stale value.
final class MsgrMigrationInAppSoundsTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAPreviousHeadDatabaseUpgradesWithInAppSoundsOn() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v20_nicknames")
        try queue.write { db in
            XCTAssertFalse(try db.columns(in: "preferences").contains { $0.name == "in_app_sounds" })
            try db.execute(sql: "UPDATE preferences SET read_receipts = 0, message_previews = 0 WHERE id = 1")
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            let column = try XCTUnwrap(try db.columns(in: "preferences").first { $0.name == "in_app_sounds" })
            XCTAssertEqual(column.type, "INTEGER")
            XCTAssertTrue(column.isNotNull)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"))
            XCTAssertEqual(row["in_app_sounds"] as Bool?, true, "an upgraded device must start with the cues on")
            XCTAssertEqual(row["read_receipts"] as Bool?, false, "the upgrade changed another preference")
            XCTAssertEqual(row["message_previews"] as Bool?, false, "the upgrade changed Show message text")
        }
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-9.5-IOS's v21_backup_paid_media is registered right after it, then MSGR-23.3-IOS's v21_stories and
        // MSGR-23.6-IOS's v22_story_replies, then MSGR-4.27-IOS's v21_notification_lookup.
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(21)),
            [
                "v20_nicknames", "v21_in_app_sounds", "v21_backup_paid_media", "v21_stories", "v22_story_replies",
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

    func testAFreshDatabaseReadsOnAndTheChoiceRoundTrips() throws {
        let store = try PreferencesStore(database: open())

        XCTAssertTrue(try store.readInAppSounds(), "a fresh install starts with In-app sounds on")
        try store.writeInAppSounds(false)
        XCTAssertFalse(try store.readInAppSounds())
        try store.writeInAppSounds(true)
        XCTAssertTrue(try store.readInAppSounds())
    }

    /// The Privacy screen's own `write` (every other switch) never touches the column, and `writeInAppSounds` never
    /// touches theirs.
    func testAPrivacyWriteLeavesInAppSoundsAlone() throws {
        let store = try PreferencesStore(database: open())
        try store.writeInAppSounds(false)
        var preferences = try store.read()
        preferences.readReceipts.toggle()

        try store.write(preferences)

        XCTAssertFalse(try store.readInAppSounds(), "a Privacy write put the default back")
        try store.writeInAppSounds(true)
        XCTAssertEqual(try store.read(), preferences, "writeInAppSounds changed another preference")
    }

    func testAMissingRowIsAFailedWriteAndACorruptRead() throws {
        let database = try open()
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM preferences")
        }
        let store = PreferencesStore(database: database)

        XCTAssertThrowsError(try store.writeInAppSounds(false)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .writeFailed)
        }
        XCTAssertThrowsError(try store.readInAppSounds()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
    }

    private func open() throws -> MsgrDatabase {
        try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: Fixture.registeredKeychain()
        )
    }
}
