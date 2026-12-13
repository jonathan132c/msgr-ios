import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-19.5-IOS: `v25_reaction_notifications` adds the owed reaction notifications after every shipped migration — on
/// a fresh install and on a device upgraded from `v24_own_stories`, which keeps every existing reaction and owes none
/// of them a notification (an old reaction is never announced by this release).
final class MsgrMigrationReactionNotificationsTests: XCTestCase {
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
        XCTAssertEqual(
            // MSGR-29.2-IOS's chat background migrations follow it.
            Array(MsgrMigrations.identifiers.suffix(14)),
            [
                "v24_own_stories", "v25_reaction_notifications", "v26_chat_background", "v27_chat_background_revision",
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

    func testAFreshInstallHasTheTable() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        try database.queue.read { db in
            XCTAssertEqual(
                try db.columns(in: "reaction_notifications").map(\.name),
                ["message_id", "sender_aci", "reacted_at", "received_at", "notified"]
            )
        }
    }

    /// Red before the migration exists: `upTo: "v25_reaction_notifications"` names no migration.
    func testAnUpgradeKeepsEveryReactionAndOwesNone() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v24_own_stories")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c', 'direct', 'p', 'Mara');
            INSERT INTO messages (id, conversation_id, timestamp, body, kind, direction)
            VALUES ('m', 'c', 1, 'hi', 'text', 'outgoing');
            INSERT INTO reactions (message_id, sender_aci, emoji, reacted_at) VALUES ('m', 'p', '❤️', 2);
            """)
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v25_reaction_notifications")

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reactions"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reaction_notifications"), 0)
        }
    }
}
