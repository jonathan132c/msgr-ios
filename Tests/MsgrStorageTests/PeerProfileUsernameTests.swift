import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-6.6-IOS: candidate usernames are a batched text projection over the encrypted store, without avatar reads
/// or one query per peer. The connection's statement trace pins the projection and bounded query count.
final class PeerProfileUsernameTests: XCTestCase {
    private static let first = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let second = "0b7d3c1a-2f4e-4a6b-8c9d-1e2f3a4b5c6d"
    private static let unnamed = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
    private static let missing = "2b3c4d5e-6f70-4b8c-9d0e-1f2a3b4c5d6e"
    private static let unrelated = "3c4d5e6f-7081-4c9d-8e0f-2a3b4c5d6e7f"

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testUsernamesReadOnlyRequestedTextInOneStatement() throws {
        let database = try XCTUnwrap(database)
        let peers = PeerProfileStore(database: database)
        try peers.rememberUsername(aci: Self.first, username: XCTUnwrap(Username("jreyes.42")))
        try peers.rememberUsername(aci: Self.second, username: XCTUnwrap(Username("anasser.17")))
        try peers.rememberUsername(aci: Self.unrelated, username: XCTUnwrap(Username("unrelated.99")))
        let key = Data(repeating: 9, count: PeerProfileStore.keyLength)
        try peers.learnProfileKey(aci: Self.first, key: key)
        try peers.learnProfileKey(aci: Self.unnamed, key: key)
        XCTAssertTrue(try peers.recordFetch(
            aci: Self.first,
            key: key,
            profile: FetchedProfile(
                name: ProfileName("Jonas Reyes"),
                about: ProfileAbout("About Jonas"),
                avatar: Data(repeating: 7, count: 64 * 1024)
            ),
            now: 1
        ))
        let recorder = trace(database)
        defer { database.queue.inDatabase { db in db.trace(nil) } }

        let usernames = try peers.usernames(acis: [
            " \n\(Self.first.uppercased()) ",
            Self.second,
            Self.first,
            Self.unnamed,
            Self.missing,
        ])

        XCTAssertEqual(usernames, [Self.first: "jreyes.42", Self.second: "anasser.17"])
        let selects = recorder.statements.filter { $0.hasPrefix("SELECT") }
        XCTAssertEqual(selects.count, 1, "username loading must not read one profile per peer")
        assertUsernameProjection(selects)
    }

    func testUsernamesBeyondTheVariableLimitUseBoundedBatchesAndDeduplicatePeers() throws {
        let database = try XCTUnwrap(database)
        let peers = PeerProfileStore(database: database)
        var expected: [String: String] = [:]
        for index in 0 ..< 1201 {
            expected[String(format: "00000000-0000-4000-8000-%012d", index)] = "peer\(index).42"
        }
        try database.queue.write { db in
            sqlite3_limit(db.sqliteConnection, SQLITE_LIMIT_VARIABLE_NUMBER, 999)
            for (aci, username) in expected {
                try db.execute(
                    sql: "INSERT INTO peer_profiles (aci, username, avatar) VALUES (?, ?, ?)",
                    arguments: [aci, username, Data(repeating: 7, count: 1024)]
                )
            }
        }
        let recorder = trace(database)
        defer { database.queue.inDatabase { db in db.trace(nil) } }
        let acis = expected.keys.sorted()

        let usernames = try peers.usernames(acis: acis + acis)

        XCTAssertEqual(usernames, expected, "a batch boundary dropped or mismatched a peer's username")
        let selects = recorder.statements.filter { $0.hasPrefix("SELECT") }
        XCTAssertGreaterThan(selects.count, 1, "the lookup exceeded the connection's 999-variable limit")
        XCTAssertLessThanOrEqual(selects.count, 3, "reads must scale with batches of unique peers")
        assertUsernameProjection(selects)
    }

    func testEmptyAndInvalidInputsPerformNoDatabaseReads() throws {
        let database = try XCTUnwrap(database)
        let peers = PeerProfileStore(database: database)
        let recorder = trace(database)
        defer { database.queue.inDatabase { db in db.trace(nil) } }

        XCTAssertEqual(try peers.usernames(acis: []), [:])
        XCTAssertThrowsError(try peers.usernames(acis: [Self.first, "not-an-aci"])) { error in
            XCTAssertEqual(error as? MsgrStorageError, .invalidAci)
        }

        XCTAssertEqual(recorder.statements, [], "empty or invalid inputs should not open a read transaction")
    }

    private func trace(_ database: MsgrDatabase) -> StatementRecorder {
        let recorder = StatementRecorder()
        database.queue.inDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event {
                    recorder.record(statement.sql)
                }
            }
        }
        return recorder
    }

    private func assertUsernameProjection(_ statements: [String], file: StaticString = #filePath, line: UInt = #line) {
        for statement in statements {
            XCTAssertTrue(
                statement.hasPrefix("SELECT aci, username FROM peer_profiles"),
                "candidate username reads must select only aci and username, without avatar or key columns",
                file: file,
                line: line
            )
        }
    }
}
