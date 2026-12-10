import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-23.17-IOS: the account's own posted stories (`own_stories`) — recorded after a post, read oldest first and
/// unexpired, expiring exactly `StoryRules.lifetimeMilliseconds` after the post, swept and cleared with the received
/// stories, played by the viewer's `own` row, and never surfacing as a received row.
final class StoryStoreOwnTests: XCTestCase {
    private static let author = "00000000-0000-4000-8000-000000000011"
    private static let now: Int64 = 1_767_312_000_000
    private static let hour: Int64 = 3_600_000

    private func text(_ body: String) -> NewOwnStory {
        NewOwnStory(kind: .text, body: body, background: "#1F5F8B", font: "mono", linkURL: "https://a.example")
    }

    func testRecordedPostIsNewestUnexpiredOwnStory() throws {
        let clock = StoryStorageClock(Self.now + Self.hour)
        try withStore(clock: clock) { _, store in
            let first = try store.recordOwnPost(text("First story"), at: Self.now)
            let second = try store.recordOwnPost(text("Second story"), at: Self.now + Self.hour)

            let stories = try store.ownStories()
            XCTAssertEqual(stories.map(\.body), ["First story", "Second story"], "oldest first")
            XCTAssertEqual(stories.last, second, "the most recent post is last")
            XCTAssertEqual(first.expiresAt, Self.now + StoryRules.lifetimeMilliseconds)
            XCTAssertEqual(second.kind, .text)
            XCTAssertEqual(second.background, "#1F5F8B")
            XCTAssertEqual(second.font, "mono")
            XCTAssertEqual(second.linkURL, "https://a.example")
            XCTAssertNil(second.preview)
        }
    }

    /// The boundary is exact: a story is gone at `timestamp + 24 h`, still there one millisecond before.
    func testAStoryExpiresAtExactlyTwentyFourHours() throws {
        let clock = StoryStorageClock(Self.now)
        try withStore(clock: clock) { _, store in
            try store.recordOwnPost(text("soon"), at: Self.now)
            clock.set(Self.now + StoryRules.lifetimeMilliseconds - 1)
            XCTAssertEqual(try store.ownStories().count, 1)
            clock.set(Self.now + StoryRules.lifetimeMilliseconds)
            XCTAssertTrue(try store.ownStories().isEmpty, "a story at now == expiresAt is expired")
        }
    }

    func testDeleteExpiredRemovesOwnRowsAtExactly24h() throws {
        try withStore(clock: StoryStorageClock(Self.now)) { database, store in
            try store.recordOwnPost(text("old"), at: Self.now - StoryRules.lifetimeMilliseconds)
            try store.recordOwnPost(text("fresh"), at: Self.now - 1)

            XCTAssertEqual(try store.deleteExpired(now: Self.now), 1)

            let left = try database.queue.read { try String.fetchAll($0, sql: "SELECT body FROM own_stories") }
            XCTAssertEqual(left, ["fresh"])
        }
    }

    /// The expiry job arms on own deadlines too, so the card flips when the last one expires.
    func testNextExpiriesIncludeOwnDeadlines() async throws {
        try await withStoreAsync(clock: StoryStorageClock(Self.now)) { _, store in
            try store.recordOwnPost(self.text("mine"), at: Self.now)
            XCTAssertEqual(try store.nextExpiry(), Self.now + StoryRules.lifetimeMilliseconds)
            var iterator = store.nextExpiries().makeAsyncIterator()
            let deadlines = try await iterator.next()
            XCTAssertEqual(deadlines, [Self.now + StoryRules.lifetimeMilliseconds])
        }
    }

    func testOwnStoriesNeverAppearAsReceivedRows() throws {
        try withStore(clock: StoryStorageClock(Self.now)) { _, store in
            try store.recordOwnPost(text("mine"), at: Self.now)
            XCTAssertTrue(try store.snapshot().isEmpty, "an own story is never a New / Viewed row")
            XCTAssertTrue(try store.records().isEmpty)
        }
    }

    /// Turning Stories off hides and then clears own stories, like every other story.
    func testDisablingStoriesHidesAndClearsOwnStories() throws {
        try withStore(clock: StoryStorageClock(Self.now)) { database, store in
            try store.recordOwnPost(text("mine"), at: Self.now)
            try database.queue.write { db in
                try db.execute(sql: "UPDATE preferences SET stories = 0 WHERE id = 1")
            }
            XCTAssertTrue(try store.ownStories().isEmpty, "a disabled Stories preference reads empty")
            try database.queue.write { db in _ = try StoryStore.clear(db) }
            let count = try database.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM own_stories") }
            XCTAssertEqual(count, 0)
        }
    }

    func testOwnViewerItemsAreOldestFirstViewedAndCarryNoAci() throws {
        try withStore(clock: StoryStorageClock(Self.now + 60000)) { _, store in
            try store.recordOwnPost(text("First story"), at: Self.now)
            try store.recordOwnPost(text("Second story"), at: Self.now + 60000)
            try store.recordOwnPost(NewOwnStory(kind: .photo, caption: "Beach"), at: Self.now + 60000)

            let items = try store.viewerItems(rowID: StoryStore.ownRowID)
            XCTAssertEqual(items.map(\.body), ["First story", "Second story", nil], "equal times keep post order")
            XCTAssertEqual(items.last?.caption, "Beach")
            XCTAssertEqual(items.last?.ownKind, .photo)
            XCTAssertEqual(items.map(\.viewed), [true, true, true], "playback starts at the first, writes nothing")
            XCTAssertEqual(Set(items.map(\.authorAci)), [""], "nothing to reply to")
            XCTAssertEqual(items.first?.background, "#1F5F8B")
            XCTAssertNil(items.last?.background)
            XCTAssertNil(items.last?.attachmentJSON)
        }
    }

    func testOwnUpdatesEmitEachPost() async throws {
        try await withStoreAsync(clock: StoryStorageClock(Self.now)) { _, store in
            var iterator = store.ownUpdates().makeAsyncIterator()
            let initial = try await iterator.next()
            XCTAssertEqual(initial, [])
            try store.recordOwnPost(self.text("mine"), at: Self.now)
            let posted = try await iterator.next()
            XCTAssertEqual(posted?.map(\.body), ["mine"])
        }
    }

    private func withStore(clock: StoryStorageClock, _ body: (MsgrDatabase, StoryStore) throws -> Void) throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        defer { try? database.close() }
        _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.author)
        try body(database, StoryStore(database: database, now: { clock.value }))
    }

    private func withStoreAsync(
        clock: StoryStorageClock, _ body: (MsgrDatabase, StoryStore) async throws -> Void
    ) async throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        defer { try? database.close() }
        try await body(database, StoryStore(database: database, now: { clock.value }))
    }
}
