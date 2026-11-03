import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.21-IOS: the app and its Notification Service Extension open the SAME `msgr.sqlite` from two processes, so the
/// file is in WAL mode (readers never block the other process's writer) with a busy timeout (a writer waits for the
/// other process's write instead of failing at once). The SQLCipher key lifecycle is unchanged.
final class MsgrDatabaseWALTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheDatabaseIsInWALMode() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let database = try MsgrDatabase.open(at: url, keychain: InMemoryKeychain())

        let mode = try database.queue.read { db in try String.fetchOne(db, sql: "PRAGMA journal_mode") }

        XCTAssertEqual(mode?.lowercased(), "wal", "two processes share this file: it must be in WAL mode")
    }

    func testEveryConnectionWaitsForABusyDatabaseInsteadOfFailingAtOnce() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let database = try MsgrDatabase.open(at: url, keychain: InMemoryKeychain())

        let timeout = try database.queue.read { db in try Int.fetchOne(db, sql: "PRAGMA busy_timeout") }

        XCTAssertGreaterThanOrEqual(timeout ?? 0, 1000, "a second process's write must be waited for, not failed")
    }
}
