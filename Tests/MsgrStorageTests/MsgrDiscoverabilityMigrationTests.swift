import GRDB
@testable import MsgrStorage
import XCTest

final class MsgrDiscoverabilityMigrationTests: XCTestCase {
    func testUpgradePreservesKnownChoicesAndRepairsPreviouslySyncedNobody() throws {
        for (choice, synced, expectedChosen, expectedSynced) in [
            ("nobody", 1, 1, 0), ("nobody", 0, 1, 0),
            ("everyone", 0, 0, 0), ("everyone", 1, 1, 1),
        ] {
            let queue = try DatabaseQueue()
            try MsgrMigrations.migrator.migrate(queue, upTo: "v9_discovery")
            try queue.write { db in
                try db.execute(sql: """
                UPDATE preferences SET find_by_number = ?, discoverability_synced = ?, username = 'mara.42'
                """, arguments: [choice, synced])
            }
            try MsgrMigrations.migrator.migrate(queue)
            try MsgrMigrations.migrator.migrate(queue)
            try queue.read { db in
                let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM preferences"))
                XCTAssertEqual(row["find_by_number"] as String, choice)
                XCTAssertEqual(row["discoverability_chosen"] as Int, expectedChosen)
                XCTAssertEqual(row["discoverability_synced"] as Int, expectedSynced)
                XCTAssertEqual(row["username"] as String, "mara.42")
            }
        }
    }
}
