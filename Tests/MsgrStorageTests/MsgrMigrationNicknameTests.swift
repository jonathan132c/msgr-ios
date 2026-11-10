import Foundation
import GRDB
@testable import MsgrStorage
import XCTest

/// MSGR-18.5-IOS: `v20_nicknames` adds the nullable `peer_profiles.nickname` / `nickname_updated_at` and widens the
/// `account_state_outbox` kind CHECK to `'nickname'` by rebuilding the table. An upgrade keeps every peer, title and
/// queued publication (ids included), invents no nickname, and the AUTOINCREMENT sequence never reuses an id.
final class MsgrMigrationNicknameTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func openQueue() throws -> DatabaseQueue {
        try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
    }

    func testAFreshInstallHasNullableNicknameColumnsAndTheNicknameKind() throws {
        let queue = try openQueue()
        try MsgrMigrations.migrator.migrate(queue)

        try queue.write { db in
            let columns = try db.columns(in: "peer_profiles")
            let nickname = try XCTUnwrap(columns.first { $0.name == "nickname" })
            XCTAssertFalse(nickname.isNotNull)
            XCTAssertEqual(nickname.type.uppercased(), "TEXT")
            let updated = try XCTUnwrap(columns.first { $0.name == "nickname_updated_at" })
            XCTAssertFalse(updated.isNotNull)
            XCTAssertEqual(updated.type.uppercased(), "INTEGER")
            try db.execute(sql: """
            INSERT INTO account_state_outbox (kind, target_author_aci, created_at) VALUES ('nickname', 'p', 1)
            """)
            XCTAssertThrowsError(try db.execute(
                sql: "INSERT INTO account_state_outbox (kind, created_at) VALUES ('appearance', 1)"
            ), "the CHECK no longer closes the kinds")
        }
    }

    func testAnUpgradeKeepsEveryPeerTitleAndQueuedPublication() throws {
        let queue = try openQueue()
        try MsgrMigrations.migrator.migrate(queue, upTo: "v19_backup_last_success")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO peer_profiles (aci, name, username) VALUES ('p1', 'Mara', 'mara.42');
            INSERT INTO conversations (id, kind, recipient_aci, title) VALUES ('c1', 'direct', 'p1', 'Mara');
            INSERT INTO account_state_outbox (kind, target_timestamp, target_author_aci, created_at)
                VALUES ('delete', 7, 'p1', 10), ('folders', NULL, NULL, 11), ('privacy', NULL, NULL, 12);
            DELETE FROM account_state_outbox WHERE kind = 'privacy';
            """)
            XCTAssertThrowsError(try db.execute(
                sql: "INSERT INTO account_state_outbox (kind, created_at) VALUES ('nickname', 1)"
            ), "before v20 the kind is refused: this test would pin nothing")
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.write { db in
            let peer = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT name, username, nickname, nickname_updated_at FROM peer_profiles WHERE aci = 'p1'"
            ))
            XCTAssertEqual(peer["name"] as String?, "Mara")
            XCTAssertEqual(peer["username"] as String?, "mara.42")
            XCTAssertNil(peer["nickname"] as String?, "the upgrade invented a nickname")
            XCTAssertNil(peer["nickname_updated_at"] as Int64?)
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = 'c1'"), "Mara")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, kind, target_timestamp, target_author_aci, created_at FROM account_state_outbox"
                    + " ORDER BY id"
            )
            XCTAssertEqual(rows.map { $0["id"] as Int64 }, [1, 2])
            XCTAssertEqual(rows.map { $0["kind"] as String }, ["delete", "folders"])
            XCTAssertEqual(rows.map { $0["target_timestamp"] as Int64? }, [7, nil])
            XCTAssertEqual(rows.map { $0["created_at"] as Int64 }, [10, 11])
            try db.execute(sql: "INSERT INTO account_state_outbox (kind, created_at) VALUES ('nickname', 13)")
            XCTAssertGreaterThan(db.lastInsertedRowID, 3, "the deleted publication's id was reused after the rebuild")
        }
    }

    func testAnUpgradePreservesTheSequenceWhenTheOutboxIsEmpty() throws {
        let queue = try openQueue()
        try MsgrMigrations.migrator.migrate(queue, upTo: "v19_backup_last_success")
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO account_state_outbox (id, kind, created_at) VALUES (41, 'folders', 1);
            DELETE FROM account_state_outbox;
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.write { db in
            try db.execute(sql: "INSERT INTO account_state_outbox (kind, created_at) VALUES ('nickname', 2)")
            XCTAssertGreaterThan(db.lastInsertedRowID, 41, "an already completed publication's id was reused")
        }
    }
}
