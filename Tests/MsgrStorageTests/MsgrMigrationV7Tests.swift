import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-4.8-IOS: `v7_preferences` adds the one-row `preferences` table to an existing database, seeded with a fresh
/// install's choices, without touching earlier rows; its CHECKs refuse a second row and an unknown visibility.
final class MsgrMigrationV7Tests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A version-6 database holding one conversation, migrated to the latest schema.
    private func upgradedVersion6Database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v6_undecryptable")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c1', 'direct', 'Ada')")
        }
        XCTAssertNil(
            try queue.read { db in
                try String.fetchOne(db, sql: "SELECT name FROM sqlite_master WHERE name = 'preferences'")
            },
            "v6 already had a preferences table"
        )
        try MsgrMigrations.migrator.migrate(queue)
        return queue
    }

    func testTheDefaultsRowExistsAfterUpgradingAVersion6Database() throws {
        let queue = try upgradedVersion6Database()

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM preferences"), 1)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences"))
            XCTAssertEqual(row["id"] as Int?, 1)
            XCTAssertEqual(row["read_receipts"] as Bool?, true)
            XCTAssertEqual(row["typing_indicators"] as Bool?, true)
            XCTAssertEqual(row["number_visibility"] as String?, "nobody")
            XCTAssertEqual(row["app_lock"] as Bool?, false)
            XCTAssertEqual(row["block_screenshots"] as Bool?, true)
            XCTAssertEqual(row["always_relay_calls"] as Bool?, false)
            XCTAssertEqual(row["registration_lock"] as Bool?, false)
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = 'c1'"), "Ada")
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
    }

    func testTheSeededRowEqualsPrivacyPreferencesDefaults() throws {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())

        XCTAssertEqual(try PreferencesStore(database: database).read(), .defaults)
    }

    func testTheChecksRefuseASecondRowAndAnUnknownVisibility() throws {
        let queue = try upgradedVersion6Database()

        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: """
            INSERT INTO preferences (
                id, read_receipts, typing_indicators, number_visibility, app_lock, block_screenshots,
                always_relay_calls, registration_lock
            ) VALUES (2, 1, 1, 'nobody', 0, 1, 0, 0)
            """)
        }, "a second preferences row was accepted")
        XCTAssertThrowsError(try queue.write { db in
            try db.execute(sql: "UPDATE preferences SET number_visibility = 'friends' WHERE id = 1")
        }, "an unknown visibility was accepted")
        XCTAssertEqual(
            try queue.read { db in try String.fetchOne(db, sql: "SELECT number_visibility FROM preferences") },
            "nobody"
        )
    }

    func testThereIsNoColumnAPinCouldBeStoredIn() throws {
        // v7's own schema: later migrations add columns (v8's username), which MsgrMigrationV8Tests pins.
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v7_preferences")

        let columns = try queue.read { db in try db.columns(in: "preferences").map(\.name) }
        XCTAssertEqual(columns, [
            "id",
            "read_receipts",
            "typing_indicators",
            "number_visibility",
            "app_lock",
            "block_screenshots",
            "always_relay_calls",
            "registration_lock",
        ])
        let types = try queue.read { db in try db.columns(in: "preferences").map(\.type) }
        XCTAssertEqual(types.filter { $0 == "TEXT" }.count, 1, "only number_visibility is text")
    }
}
