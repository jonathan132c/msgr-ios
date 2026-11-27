import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// `MsgrDatabase.applyKey`: the suite derives the SQLCipher key with ONE PBKDF2 iteration, not the default 256,000, so
/// the encrypted opens that dominated MsgrStorageTests' time stay cheap. Memory security and encryption are unchanged.
final class MsgrDatabaseKeyDerivationTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheSuiteOpensWithOneIterationAndMemorySecurityStaysOn() throws {
        #if DEBUG && os(macOS)
            XCTAssertTrue(MsgrDatabase.fastTestKeyDerivation, "XCTest is loaded in a DEBUG macOS test process")
            let iterations = 1
        #else
            XCTAssertFalse(MsgrDatabase.fastTestKeyDerivation, "release builds and iOS keep the default derivation")
            let iterations = 256_000
        #endif
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }

        try database.queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA kdf_iter"), iterations)
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA cipher_memory_security"), 1)
        }
    }

    /// A file keyed through `applyKey` opens through the production path, and a connection keyed WITHOUT it (the
    /// default 256,000 iterations) cannot read it: the derivation really changed, the key did not.
    func testAFileKeyedByApplyKeyOpensInProductionAndNotWithTheDefaultDerivation() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let keychain = InMemoryKeychain()
        let key = Data(repeating: 0x5A, count: MsgrDatabase.keyLength)
        try keychain.set(key, for: .dbKey)
        var keyed = Configuration()
        keyed.prepareDatabase { db in try MsgrDatabase.applyKey(key, to: db) }
        let queue = try DatabaseQueue(path: url.path, configuration: keyed)
        try queue.write { db in try db.execute(sql: "CREATE TABLE probe (id INTEGER)") }
        try queue.close()

        var defaultDerivation = Configuration()
        defaultDerivation.prepareDatabase { db in try db.usePassphrase(key) }
        XCTAssertThrowsError(
            try DatabaseQueue(path: url.path, configuration: defaultDerivation)
                .read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") }
        ) { error in
            XCTAssertEqual(
                (error as? DatabaseError)?.resultCode,
                .SQLITE_NOTADB,
                "a wrong derivation, not another failure"
            )
        }

        let database = try MsgrDatabase.open(at: url, keychain: keychain)
        defer { try? database.close() }
        XCTAssertTrue(try database.queue.read { db in try db.tableExists("probe") })
    }
}
