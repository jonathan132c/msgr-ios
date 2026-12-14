import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.263-IOS: another own device's group `screenshotPolicy` copies are ordered newest-stamp-wins per group
/// (`GroupStore.applyOwnScreenshotChange`), so a copy that arrives late changes neither the flag nor the system rows.
final class MessageStoreScreenshotOwnSyncOrderTests: XCTestCase {
    private static let group = "00000000-0000-4000-8000-0000000000b1"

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

    /// A confirmed group that already blocks screenshots, then its own-device copy `on` @ 2000 applied.
    private func groupWithANewerOnSync() throws -> GroupStore {
        let groups = try GroupStore(database: XCTUnwrap(database))
        try groups.save(GroupRecord(
            id: Self.group, key: nil, revision: 1, name: "Tenants", blockScreenshotters: true
        ))
        try own(true, at: 2000, guid: "g-on")
        return groups
    }

    private func own(_ on: Bool, at timestamp: Int64, guid: String) throws {
        let outcome = try MessageStore(database: XCTUnwrap(database)).applyOwnGroupScreenshotPolicySync(
            groupID: Self.group, on: on, timestamp: timestamp, guid: guid, receivedAt: 1
        )
        XCTAssertEqual(outcome, .screenshotPolicyApplied, "the guid is recorded whatever the stamp says")
    }

    private func bodies() throws -> [String?] {
        try XCTUnwrap(database).queue.read { db in
            try Row.fetchAll(db, sql: "SELECT body FROM messages ORDER BY timestamp, rowid").map { $0["body"] }
        }
    }

    /// An older "off" arriving after a newer "on" can neither lower the flag nor write a stale "You stopped" row.
    func testAnOlderOwnGroupSyncAfterANewerOneChangesNothing() throws {
        let groups = try groupWithANewerOnSync()

        try own(false, at: 1000, guid: "g-off")

        XCTAssertEqual(try groups.group(id: Self.group)?.blockScreenshotters, true)
        XCTAssertEqual(try bodies(), [])
    }

    /// The anti-over-block guard: a genuinely newer copy still applies, flag and row.
    func testANewerOwnGroupSyncStillApplies() throws {
        let groups = try groupWithANewerOnSync()

        try own(false, at: 3000, guid: "g-new")

        XCTAssertEqual(try groups.group(id: Self.group)?.blockScreenshotters, false)
        XCTAssertEqual(try bodies(), ["You stopped requiring screenshot blocking"])
    }

    /// A different guid with the stamp and value of the last applied copy adds nothing.
    func testAnEqualStampOwnGroupSyncChangesNothing() throws {
        let groups = try groupWithANewerOnSync()

        try own(true, at: 2000, guid: "g-on-again")

        XCTAssertEqual(try groups.group(id: Self.group)?.blockScreenshotters, true)
        XCTAssertEqual(try bodies(), [])
    }

    /// Ties resolve toward "on": an "off" with the stamp of a stored "on" never lowers the flag.
    func testAnEqualStampOffNeverBeatsOn() throws {
        let groups = try groupWithANewerOnSync()

        try own(false, at: 2000, guid: "g-tie-off")

        XCTAssertEqual(try groups.group(id: Self.group)?.blockScreenshotters, true)
        XCTAssertEqual(try bodies(), [])
    }
}
