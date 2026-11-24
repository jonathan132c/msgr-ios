import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.21-IOS: the app and its Notification Service Extension open the SAME `msgr.sqlite` from two processes, so
/// every connection has a busy timeout (a transaction waits for the other process's instead of failing at once). The
/// file is in rollback-journal mode, not WAL: an idle WAL connection holds a lock on the file, and iOS kills an app
/// suspended holding one in the App Group (`0xdead10cc`). The SQLCipher key lifecycle is unchanged.
final class MsgrDatabaseJournalTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheDatabaseIsInRollbackJournalMode() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let database = try MsgrDatabase.open(at: url, keychain: InMemoryKeychain())

        let mode = try database.queue.read { db in try String.fetchOne(db, sql: "PRAGMA journal_mode") }

        XCTAssertEqual(mode?.lowercased(), "delete", "an idle WAL connection locks the shared file across suspension")
    }

    func testEveryConnectionWaitsForABusyDatabaseInsteadOfFailingAtOnce() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let database = try MsgrDatabase.open(at: url, keychain: InMemoryKeychain())

        let timeout = try database.queue.read { db in try Int.fetchOne(db, sql: "PRAGMA busy_timeout") }

        XCTAssertGreaterThanOrEqual(timeout ?? 0, 1000, "a second process's write must be waited for, not failed")
    }
}
