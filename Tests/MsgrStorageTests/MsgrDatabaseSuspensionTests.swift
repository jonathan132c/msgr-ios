import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// Suspension notifications are process-wide. Every case restores them, including on assertion failure.
final class MsgrDatabaseSuspensionTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    func testSuspendedWriteThrowsReleasesSQLiteLockAndResumes() throws {
        for existing in [false, true] {
            let root = try Fixture.tempDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let url = Fixture.databaseURL(in: root)
            let keychain = InMemoryKeychain()
            try MsgrDatabase.open(at: url, keychain: keychain).close()
            let database: MsgrDatabase = if existing {
                try MsgrDatabase.openExisting(at: url, keychain: keychain)
            } else {
                try MsgrDatabase.open(at: url, keychain: keychain)
            }
            defer { try? database.close() }
            let other = try independentQueue(at: url, keychain: keychain)
            defer { try? other.close() }
            try database.queue.write { db in try db.execute(sql: "CREATE TABLE suspension_probe (value INTEGER)") }

            MsgrDatabase.suspend()
            XCTAssertThrowsError(try database.queue.write { db in
                try db.execute(sql: "INSERT INTO suspension_probe VALUES (1)")
            }) { error in self.assertInterrupted(error) }
            // No observation on this queue: it stands for the other process. Zero timeout proves immediate release.
            try other.writeWithoutTransaction { db in
                try db.execute(sql: "BEGIN IMMEDIATE")
                try db.execute(sql: "ROLLBACK")
            }
            MsgrDatabase.resume()
            try database.queue.write { db in try db.execute(sql: "INSERT INTO suspension_probe VALUES (2)") }
            let values = try database.queue.read { try Int.fetchAll($0, sql: "SELECT value FROM suspension_probe") }
            XCTAssertEqual(values, [2])
        }
    }

    func testSuspensionRollsBackAnInProgressWriteWithoutChangingTheFile() throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = Fixture.databaseURL(in: root)
        let database = try MsgrDatabase.open(at: url, keychain: InMemoryKeychain())
        defer { try? database.close() }
        try database.queue.write { db in
            try db.execute(sql: "CREATE TABLE suspension_probe (value INTEGER)")
            try db.execute(sql: "INSERT INTO suspension_probe VALUES (7)")
        }
        try database.queue.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
        let before = try Data(contentsOf: url)

        XCTAssertThrowsError(try database.queue.write { db in
            try db.execute(sql: "INSERT INTO suspension_probe VALUES (99)")
            MsgrDatabase.suspend()
            // The transaction is still open and keeps writing. GRDB lets only lock-RELEASING statements through while
            // suspended: the next write rolls the whole transaction (the sentinel included) back and throws.
            try db.execute(sql: "INSERT INTO suspension_probe VALUES (100)")
        }) { error in self.assertInterrupted(error) }

        MsgrDatabase.resume()
        XCTAssertEqual(try database.queue.read { try Int.fetchAll($0, sql: "SELECT value FROM suspension_probe") }, [7])
        // Checkpoint after rollback: uncommitted WAL frames must never change the main encrypted file.
        try database.queue.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        let wal = URL(fileURLWithPath: url.path + "-wal")
        if FileManager.default.fileExists(atPath: wal.path) {
            XCTAssertTrue(try Data(contentsOf: wal).isEmpty)
        }
    }

    private func independentQueue(at url: URL, keychain: InMemoryKeychain) throws -> DatabaseQueue {
        let key = try XCTUnwrap(keychain.get(.dbKey))
        var configuration = Configuration()
        configuration.busyMode = .immediateError
        configuration.observesSuspensionNotifications = false
        configuration.prepareDatabase { db in try db.usePassphrase(key) }
        return try DatabaseQueue(path: url.path, configuration: configuration)
    }

    private func assertInterrupted(_ error: any Error, file: StaticString = #filePath, line: UInt = #line) {
        guard let error = error as? DatabaseError else {
            return XCTFail("expected GRDB interruption", file: file, line: line)
        }
        XCTAssertTrue(
            error.resultCode == .SQLITE_INTERRUPT || error.resultCode == .SQLITE_ABORT,
            "expected interrupt or abort, got \(error.resultCode)", file: file, line: line
        )
    }
}
