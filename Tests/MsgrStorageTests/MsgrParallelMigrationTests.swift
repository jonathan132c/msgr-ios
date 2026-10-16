import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// Both independently shipped schema histories must upgrade without erasing data.
final class MsgrParallelMigrationTests: XCTestCase {
    func testTestFlightProfileHistoryUpgradesToAttachmentsAndGroups() throws {
        let queue = try DatabaseQueue()
        try MsgrMigrations.migrator.migrate(queue, upTo: "v9_disappearing")
        // This is the actual profile branch's additive suffix, with none of main's intervening migrations.
        var profileHistory = DatabaseMigrator()
        MsgrMigrations.registerV9(&profileHistory)
        MsgrMigrations.registerV10(&profileHistory)
        try profileHistory.migrate(queue)
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c', 'direct', 'peer', 'Existing peer');
            INSERT INTO messages (id, conversation_id, timestamp, body, kind) VALUES ('m', 'c', 1, 'keep me', 'text');
            INSERT INTO local_profile (id, profile_key, name) VALUES (1, zeroblob(32), 'Existing profile');
            UPDATE preferences SET find_by_number = 'nobody', discoverability_chosen = 1;
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        try MsgrMigrations.migrator.migrate(queue)
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm'"), "keep me")
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT name FROM local_profile"), "Existing profile")
            XCTAssertEqual(try Data.fetchOne(db, sql: "SELECT profile_key FROM local_profile"), Data(count: 32))
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT find_by_number FROM preferences"), "nobody")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT discoverability_chosen FROM preferences"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM attachments"), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM groups"), 0)
            XCTAssertTrue(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
            XCTAssertEqual(
                try MsgrMigrations.migrator.appliedIdentifiers(db).sorted(),
                MsgrMigrations.identifiers.sorted()
            )
        }
    }

    func testMainHistoryPreservesExistingGroupsWhenProfilesAreAdded() throws {
        let queue = try DatabaseQueue()
        try MsgrMigrations.migrator.migrate(queue, upTo: "v11_group_confirmation")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO conversations (id, kind, title) VALUES ('g', 'group', 'Existing group');
            INSERT INTO groups (id, conversation_id, server_confirmed) VALUES ('group', 'g', 1);
            INSERT INTO messages (id, conversation_id, timestamp, body, kind)
            VALUES ('m', 'g', 1, 'keep group', 'text');
            """)
        }
        try MsgrMigrations.migrator.migrate(queue)
        try MsgrMigrations.migrator.migrate(queue)
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT body FROM messages WHERE id = 'm'"), "keep group")
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT server_confirmed FROM groups"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM local_profile"), 0)
            XCTAssertTrue(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
        }
    }
}
