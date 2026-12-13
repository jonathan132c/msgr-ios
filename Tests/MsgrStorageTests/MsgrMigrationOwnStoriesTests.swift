import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.17-IOS: `v24_own_stories` adds the account's own posted stories after every shipped migration — on a fresh
/// install and on a device upgraded from `v21_notification_lookup`, which keeps every existing row.
final class MsgrMigrationOwnStoriesTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testItFollowsEveryShippedMigration() {
        // MSGR-19.5-IOS's v25_reaction_notifications follows it.
        // MSGR-29.2-IOS's chat background migrations follow that.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(15)),
            [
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

    func testAFreshInstallHasTheOwnStoriesTable() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        try database.queue.read { db in
            XCTAssertEqual(try db.columns(in: "own_stories").map(\.name), [
                "id", "kind", "body", "background", "font", "caption", "link_url", "preview", "timestamp",
                "expires_at",
            ])
        }
    }

    /// Red before the migration exists: `upTo: "v24_own_stories"` names no migration and the table is missing.
    func testAnUpgradeKeepsEveryStoryAndAddsAnEmptyTable() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v21_notification_lookup")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO stories (authorAci, timestamp, body, background, font, receivedAt, expiresAt, viewed)
            VALUES ('a', 1, 'hello', '#3E6B14', 'display', 1, 2, 0);
            """)
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v24_own_stories")

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM stories"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM own_stories"), 0)
        }
    }

    /// The schema refuses a kind outside text / photo / video.
    func testTheSchemaRefusesAnUnknownKind() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        XCTAssertThrowsError(try database.queue.write { db in
            try db.execute(sql: """
            INSERT INTO own_stories (id, kind, timestamp, expires_at) VALUES ('x', 'audio', 1, 2)
            """)
        })
    }
}
