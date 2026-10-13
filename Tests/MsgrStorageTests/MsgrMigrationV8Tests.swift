import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-4.9-IOS: `v8_username` adds a nullable `username` column to the existing `preferences` row without touching
/// the stored choices; NULL means the account has no username.
final class MsgrMigrationV8Tests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAVersion7RowKeepsItsChoicesAndGainsANullUsername() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v7_preferences")
        try queue.write { db in
            try db.execute(sql: """
            UPDATE preferences SET read_receipts = 0, number_visibility = 'everyone', registration_lock = 1
            WHERE id = 1
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM preferences"), 1)
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM preferences"))
            XCTAssertEqual(row["read_receipts"] as Bool?, false)
            XCTAssertEqual(row["typing_indicators"] as Bool?, true)
            XCTAssertEqual(row["number_visibility"] as String?, "everyone")
            XCTAssertEqual(row["registration_lock"] as Bool?, true)
            XCTAssertTrue(row.hasColumn("username"))
            XCTAssertNil(row["username"] as String?)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
    }

    func testTheUsernameIsTheOnlyNewColumnAndItIsNullableText() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue)

        let columns = try queue.read { db in try db.columns(in: "preferences") }
        XCTAssertEqual(columns.map(\.name).last, "username")
        XCTAssertEqual(columns.count, 9)
        let username = try XCTUnwrap(columns.last)
        XCTAssertEqual(username.type, "TEXT")
        XCTAssertFalse(username.isNotNull)
    }
}
