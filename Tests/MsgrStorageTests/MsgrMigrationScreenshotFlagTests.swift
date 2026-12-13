import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: `v34_peer_screenshot_flag` follows every shipped migration and adds
/// `peer_profiles.screenshots_allowed`
/// to a database that already holds fetched profiles, keeping every existing value and reading 0 ("no dot") for them.
final class MsgrMigrationScreenshotFlagTests: XCTestCase {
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
            Array(MsgrMigrations.identifiers.suffix(2)),
            ["v36_screenshot_policy", "v34_peer_screenshot_flag"]
        )
    }

    /// Red before the migration exists: `upTo: "v34_peer_screenshot_flag"` names no migration, no column exists.
    func testAnUpgradeKeepsEveryPeerProfileAndReadsNoFlagForIt() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v33_group_wipe")
        try queue.write { db in
            XCTAssertFalse(try db.columns(in: "peer_profiles").map(\.name).contains("screenshots_allowed"))
            try db.execute(
                sql: """
                INSERT INTO peer_profiles (aci, profile_key, name, avatar, fetched_at, needs_fetch)
                VALUES ('p1', zeroblob(32), 'Mara', X'FFD8FFE0', 42, 0)
                """
            )
        }
        let before = try queue.read { db in try Row.fetchOne(db, sql: "SELECT * FROM peer_profiles") }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v34_peer_screenshot_flag")

        try queue.read { db in
            let column = try XCTUnwrap(try db.columns(in: "peer_profiles").first { $0.name == "screenshots_allowed" })
            XCTAssertEqual(column.type, "INTEGER")
            XCTAssertTrue(column.isNotNull)
            XCTAssertEqual(column.defaultValueSQL, "0")
            let row = try XCTUnwrap(try Row.fetchOne(db, sql: "SELECT * FROM peer_profiles"))
            let kept = try XCTUnwrap(before)
            for name in kept.columnNames {
                XCTAssertEqual(row[name] as DatabaseValue, kept[name] as DatabaseValue, "\(name) changed")
            }
            XCTAssertEqual(row["screenshots_allowed"] as Int?, 0, "an existing profile invented a flag")
        }
    }
}
