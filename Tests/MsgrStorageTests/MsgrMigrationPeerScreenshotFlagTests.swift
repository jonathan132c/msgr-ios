import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: `v38_peer_screenshot_flag` adds `peer_profiles.screenshots_allowed` without touching an existing row:
/// every upgraded peer reads "not allowed" (no dot) until its next fetch opens a true flag.
final class MsgrMigrationPeerScreenshotFlagTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUpgradedPeerRowKeepsItsFieldsAndReadsNotAllowed() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v37_screenshot_lock")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO peer_profiles (aci, name) VALUES ('a', 'Mara')")
            XCTAssertFalse(try db.columns(in: "peer_profiles").contains { $0.name == "screenshots_allowed" })
        }
        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT name FROM peer_profiles WHERE aci = 'a'"), "Mara")
            XCTAssertEqual(
                try Int.fetchOne(db, sql: "SELECT screenshots_allowed FROM peer_profiles WHERE aci = 'a'"),
                0
            )
            let column = try XCTUnwrap(db.columns(in: "peer_profiles").first { $0.name == "screenshots_allowed" })
            XCTAssertTrue(column.isNotNull)
        }
    }

    func testItIsTheNewestMigration() {
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v38_peer_screenshot_flag")
    }
}
