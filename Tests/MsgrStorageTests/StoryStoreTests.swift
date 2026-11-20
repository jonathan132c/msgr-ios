import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

final class StoryStoreTests: XCTestCase {
    private static let author = "00000000-0000-4000-8000-000000000011"
    private static let now: Int64 = 1_767_312_000_000

    func testReceiptDeduplicatesBothKeysAndUsesEarlierClockWithoutOverwriting() throws {
        try withStore { database, store in
            let story = text(Self.now + 1000)
            XCTAssertNil(try store.receive(story, authorAci: Self.author, guid: "a", receivedAt: Self.now))
            XCTAssertEqual(
                try store.receive(story, authorAci: Self.author, guid: "a", receivedAt: Self.now), .duplicate
            )
            try store.markViewed(authorAci: Self.author, timestamp: story.timestamp)
            XCTAssertEqual(try store.receive(
                text(story.timestamp, body: "overwrite"),
                authorAci: Self.author,
                guid: "b",
                receivedAt: Self.now
            ), .duplicate)
            let row = try XCTUnwrap(store.records().first)
            XCTAssertEqual(row.content.body, "hello")
            XCTAssertTrue(row.viewed, "a new guid with the same author/timestamp must preserve viewed state")
            XCTAssertEqual(row.expiresAt, Self.now + 86_400_000)
            XCTAssertEqual(try MessageStore(database: database).isProcessed(guid: "b"), true)
            XCTAssertEqual(try Fixture.count(database, "SELECT COUNT(*) FROM messages", []), 0)
        }
    }

    func testAuthorizationAndInvalidDocumentsRecordOnlyGuid() throws {
        try withStore { database, store in
            let absent = UUID().uuidString
            XCTAssertEqual(try store.receive(
                text(Self.now),
                authorAci: absent,
                guid: "absent",
                receivedAt: Self.now
            ), .unauthorized)
            XCTAssertEqual(try store.receive(
                nil,
                authorAci: Self.author,
                guid: "malformed",
                receivedAt: Self.now
            ), .malformed)
            let group = UUID().uuidString
            let content = NewStory(timestamp: Self.now, groupId: group, body: "x", background: "#3E6B14", font: "body")
            XCTAssertEqual(try store.receive(
                content,
                authorAci: Self.author,
                guid: "group",
                receivedAt: Self.now
            ), .unauthorized)
            XCTAssertTrue(try store.records().isEmpty)
            XCTAssertEqual(try Fixture.count(database, "SELECT COUNT(*) FROM processed_envelopes", []), 3)
            XCTAssertEqual(try Fixture.count(database, "SELECT COUNT(*) FROM conversations", []), 1)
        }
    }

    func testSnapshotAccumulatesALargeGroupAcrossAuthorsWithoutLosingUpdates() throws {
        try withStore { database, store in
            let group = "00000000-0000-4000-8000-000000000021"
            let otherAuthor = "00000000-0000-4000-8000-000000000022"
            _ = try GroupStore(database: database).save(GroupRecord(
                id: group, key: nil, revision: 1, name: "Large group",
                members: [GroupMember(aci: Self.author, role: .member), GroupMember(aci: otherAuthor, role: .member)]
            ), conversationID: "large-group")
            try database.queue.write { db in
                // One transaction seeds interleaved authors, equal timestamps, and mixed viewed states.
                for index in (0 ..< 512).reversed() {
                    let author = index.isMultiple(of: 2) ? Self.author : otherAuthor
                    let timestamp = Self.now - Int64(index / 2)
                    try db.execute(sql: """
                    INSERT INTO stories (authorAci, timestamp, groupId, body, background, font,
                                         receivedAt, expiresAt, viewed)
                    VALUES (?, ?, ?, 'fixture', '#3E6B14', 'body', ?, ?, ?)
                    """, arguments: [
                        author,
                        timestamp,
                        group,
                        Self.now,
                        timestamp + 86_400_000,
                        index.isMultiple(of: 3),
                    ])
                }
                try db.execute(sql: """
                INSERT INTO stories (authorAci, timestamp, groupId, body, background, font,
                                     receivedAt, expiresAt, viewed)
                VALUES (?, ?, ?, 'expired', '#3E6B14', 'body', ?, ?, 0)
                """, arguments: [Self.author, Self.now - 86_400_000, group, Self.now, Self.now])
            }
            XCTAssertNil(try store.receive(
                text(Self.now + 1),
                authorAci: Self.author,
                guid: "direct",
                receivedAt: Self.now
            ))

            let rows = try store.snapshot()
            XCTAssertEqual(rows.map(\.isGroup), [false, true])
            let row = try XCTUnwrap(rows.last)
            XCTAssertEqual(row.id, "group-large-group")
            XCTAssertEqual(row.name, "Large group")
            XCTAssertEqual(row.updates.count, 512)
            XCTAssertEqual(row.updates.map(\.timestamp), (0 ..< 512).map { Self.now - Int64($0 / 2) })
            XCTAssertEqual(row.updates.filter(\.viewed).count, 171)
            XCTAssertTrue(row.updates.allSatisfy { $0.expiresAt > Self.now })
        }
    }

    func testExpiryFiltersSnapshotsEvenWhenPhysicalDeletionFails() throws {
        try withStore { database, _ in
            let clock = StoryStorageClock(Self.now)
            let store = StoryStore(database: database, now: { clock.value })
            XCTAssertNil(try store.receive(
                text(Self.now - 86_399_999),
                authorAci: Self.author,
                guid: "a",
                receivedAt: Self.now
            ))
            XCTAssertEqual(try store.snapshot().count, 1)
            try database.queue.write { db in
                try db.execute(sql: """
                CREATE TEMP TRIGGER abort_delete BEFORE DELETE ON stories
                BEGIN SELECT RAISE(ABORT, 'injected'); END
                """)
            }
            clock.set(Self.now + 1)
            XCTAssertThrowsError(try store.deleteExpired(now: clock.value))
            XCTAssertEqual(try store.records().count, 1)
            XCTAssertTrue(try store.snapshot().isEmpty)
        }
    }

    func testDisableAndClearFailureRollBackPreferenceAndRowsTogether() throws {
        try withStore { database, store in
            _ = try store.receive(text(Self.now), authorAci: Self.author, guid: "a", receivedAt: Self.now)
            try database.queue.write { db in
                try db.execute(sql: """
                CREATE TEMP TRIGGER abort_clear BEFORE DELETE ON stories
                BEGIN SELECT RAISE(ABORT, 'injected'); END
                """)
            }
            var off = PrivacyPreferences.defaults
            off.stories = false
            XCTAssertThrowsError(try PreferencesStore(database: database).write(off))
            XCTAssertTrue(try PreferencesStore(database: database).read().stories)
            XCTAssertEqual(try store.records().count, 1)
            try database.queue.write { try $0.execute(sql: "DROP TRIGGER abort_clear") }
            try PreferencesStore(database: database).write(off)
            XCTAssertTrue(try store.records().isEmpty)
            XCTAssertEqual(try store.receive(
                text(Self.now + 1),
                authorAci: Self.author,
                guid: "b",
                receivedAt: Self.now
            ), .disabled)
            try PreferencesStore(database: database).write(.defaults)
            XCTAssertTrue(try store.snapshot().isEmpty)
        }
    }

    private func text(_ timestamp: Int64, body: String = "hello") -> NewStory {
        NewStory(timestamp: timestamp, body: body, background: "#3E6B14", font: "display")
    }

    private func withStore(_ body: (MsgrDatabase, StoryStore) throws -> Void) throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        defer { try? database.close() }
        _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.author)
        try body(database, StoryStore(database: database, now: { Self.now }))
    }
}

final class StoryStorageClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(_ value: Int64) {
        current = value
    }

    var value: Int64 {
        lock.withLock { current }
    }

    func set(_ value: Int64) {
        lock.withLock { current = value }
    }
}
