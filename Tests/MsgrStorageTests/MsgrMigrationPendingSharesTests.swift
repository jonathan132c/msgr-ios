import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-28.4-IOS: `v30_pending_shares` adds the share extension's hand-off table after every shipped migration — on a
/// fresh install and on a device upgraded from `v29_chat_background_photos`, which keeps every existing row.
final class MsgrMigrationPendingSharesTests: XCTestCase {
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
        // MSGR-11.207-IOS's v31_pending_shares_conversation follows it, then MSGR-6.16-IOS's v32_group_avatar.
        // MSGR-33.15-IOS's v33_group_wipe follows that, then MSGR-33.10-IOS's v36_screenshot_policy, then
        // MSGR-33.7-IOS's v34_peer_screenshot_flag last.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(9)),
            [
                "v29_chat_background_photos", "v30_pending_shares", "v31_pending_shares_conversation",
                "v32_group_avatar", "v33_group_wipe", "v34_own_story_videos",
                "v35_direct_disbands", "v36_screenshot_policy", "v34_peer_screenshot_flag",
            ]
        )
    }

    /// MSGR-11.207-IOS (MSGR-28.4-IOS review nit): `conversation_id` cascades on a conversation delete, so it is
    /// indexed — the delete finds its pending shares by an index search, not a table scan.
    func testTheConversationIndexExists() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        try database.queue.read { db in
            XCTAssertTrue(try Self.indexNames(db).contains("pending_shares_conversation"))
            XCTAssertEqual(
                try String.fetchAll(db, sql: "SELECT name FROM pragma_index_info('pending_shares_conversation')"),
                ["conversation_id"]
            )
        }
    }

    /// MSGR-11.207-IOS: a device upgraded from `v30_pending_shares` keeps its pending shares and gains the index.
    func testAnUpgradeFromV30AddsTheIndexAndKeepsRows() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v30_pending_shares")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c', 'direct', 'A')")
            try db.execute(sql: """
            INSERT INTO pending_shares (id, conversation_id, kind, body, created_at, position)
            VALUES ('s', 'c', 'text', 'x', 1, 0)
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM pending_shares WHERE id = 's'"), "x")
            XCTAssertTrue(try Self.indexNames(db).contains("pending_shares_conversation"))
        }
    }

    private static func indexNames(_ db: Database) throws -> [String] {
        try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'pending_shares'"
        )
    }

    func testAFreshInstallHasThePendingSharesTable() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        try database.queue.read { db in
            XCTAssertEqual(try db.columns(in: "pending_shares").map(\.name), [
                "id", "conversation_id", "kind", "body", "content_type", "byte_count", "local_file", "local_key",
                "local_nonce", "created_at", "position",
            ])
        }
    }

    /// Red before the migration exists: `upTo: "v30_pending_shares"` names no migration and the table is missing.
    func testAnUpgradeKeepsEveryConversationAndAddsAnEmptyTable() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v29_chat_background_photos")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title, draft) VALUES ('c', 'direct', 'A', 'hi')")
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v30_pending_shares")

        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT draft FROM conversations WHERE id = 'c'"), "hi")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_shares"), 0)
        }
    }

    /// The schema takes a well-formed text row and refuses an unknown kind, a text without a body, an image without its
    /// key material and an unknown conversation.
    func testTheSchemaRefusesMalformedRows() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        try database.queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c', 'direct', 'A')")
        }

        let insert = "INSERT INTO pending_shares"
        let text = "\(insert) (id, conversation_id, kind, body, created_at, position) VALUES"
        let valid = "\(text) ('0', 'c', 'text', 'x', 1, 0)"
        XCTAssertNoThrow(try database.queue.write { db in try db.execute(sql: valid) })
        for sql in [
            "\(text) ('1', 'c', 'video', 'x', 1, 0)",
            "\(insert) (id, conversation_id, kind, created_at, position) VALUES ('2', 'c', 'text', 1, 0)",
            """
            \(insert) (id, conversation_id, kind, content_type, byte_count, local_file, created_at, position)
            VALUES ('3', 'c', 'image', 'image/jpeg', 1, 'f', 1, 0)
            """,
            "\(text) ('4', 'nope', 'text', 'x', 1, 0)",
        ] {
            XCTAssertThrowsError(try database.queue.write { db in try db.execute(sql: sql) }, sql)
        }
    }
}
