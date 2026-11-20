import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-23.12-IOS: the viewer's read API over the existing `stories` table — one row's unexpired stories, oldest
/// first, keyed by the Stories tab's row id; viewed state stays the existing column.
final class StoryStoreViewerTests: XCTestCase {
    private static let author = "00000000-0000-4000-8000-000000000011"
    private static let other = "00000000-0000-4000-8000-000000000022"
    private static let group = "00000000-0000-4000-8000-000000000021"
    private static let now: Int64 = 1_767_312_000_000

    func testDirectRowReadsOnlyItsAuthorsUnexpiredStoriesOldestFirst() throws {
        try withStore { _, store, conversation in
            for (age, body) in [(Int64(3_600_000), "newest"), (7_200_000, "middle"), (86_340_000, "oldest")] {
                XCTAssertNil(try store.receive(
                    text(Self.now - age, body: body),
                    authorAci: Self.author,
                    guid: body,
                    receivedAt: Self.now
                ))
            }
            try store.markViewed(authorAci: Self.author, timestamp: Self.now - 86_340_000)
            let items = try store.viewerItems(rowID: "direct-\(conversation)")
            XCTAssertEqual(items.map(\.body), ["oldest", "middle", "newest"])
            XCTAssertEqual(items.map(\.viewed), [true, false, false])
            XCTAssertEqual(items.first?.expiresAt, Self.now - 86_340_000 + StoryRules.lifetimeMilliseconds)
            XCTAssertEqual(items.first?.authorAci, Self.author)
            XCTAssertEqual(items.first?.background, "#3E6B14")
            XCTAssertEqual(items.first?.font, "display")
        }
    }

    func testExpiredStoriesAndUnknownRowsReadEmpty() throws {
        let clock = StoryStorageClock(Self.now)
        try withStore(clock: clock) { _, store, conversation in
            XCTAssertNil(try store.receive(
                text(Self.now - 86_340_000, body: "soon"),
                authorAci: Self.author,
                guid: "soon",
                receivedAt: Self.now
            ))
            XCTAssertEqual(try store.viewerItems(rowID: "direct-\(conversation)").count, 1)
            clock.set(Self.now + 60000)
            XCTAssertTrue(try store.viewerItems(rowID: "direct-\(conversation)").isEmpty)
            XCTAssertTrue(try store.viewerItems(rowID: "direct-unknown").isEmpty)
            XCTAssertTrue(try store.viewerItems(rowID: conversation).isEmpty)
        }
    }

    func testGroupRowCombinesItsMembersStoriesAndKeepsPointerCaptionAndLink() throws {
        try withStore { database, store, conversation in
            _ = try GroupStore(database: database).save(GroupRecord(
                id: Self.group, key: nil, revision: 1, name: "Tenants Union",
                members: [GroupMember(aci: Self.author, role: .member), GroupMember(aci: Self.other, role: .member)]
            ), conversationID: "tenants")
            let pointer = #"{"contentType":"image/jpeg"}"#
            try database.queue.write { db in
                for (author, age, json) in [(Self.other, Int64(1000), pointer), (Self.author, 2000, nil)] {
                    try db.execute(sql: """
                    INSERT INTO stories (authorAci, timestamp, groupId, body, background, font, attachmentJSON,
                                         caption, linkURL, receivedAt, expiresAt, viewed)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 'cap', 'https://a.example', ?, ?, 0)
                    """, arguments: [
                        author, Self.now - age, Self.group, json == nil ? "text" : nil,
                        json == nil ? "#3E6B14" : nil, json == nil ? "body" : nil, json, Self.now,
                        Self.now + 1000,
                    ])
                }
            }
            XCTAssertNil(
                try store.receive(text(Self.now - 500), authorAci: Self.author, guid: "d", receivedAt: Self.now)
            )
            let items = try store.viewerItems(rowID: "group-tenants")
            XCTAssertEqual(items.map(\.authorAci), [Self.author, Self.other])
            XCTAssertEqual(items.last?.attachmentJSON, pointer)
            XCTAssertEqual(items.last?.caption, "cap")
            XCTAssertEqual(items.last?.linkURL, "https://a.example")
            XCTAssertEqual(try store.viewerItems(rowID: "direct-\(conversation)").map(\.body), ["hello"])
        }
    }

    func testDisabledStoriesReadEmpty() throws {
        try withStore { database, store, conversation in
            XCTAssertNil(try store.receive(text(Self.now), authorAci: Self.author, guid: "a", receivedAt: Self.now))
            try database.queue.write { try $0.execute(sql: "UPDATE preferences SET stories = 0 WHERE id = 1") }
            XCTAssertTrue(try store.viewerItems(rowID: "direct-\(conversation)").isEmpty)
        }
    }

    func testDirectConversationIDResolvesAnExistingChatOnlyAndNeverCreatesOne() throws {
        try withStore { database, store, conversation in
            XCTAssertEqual(try store.directConversationID(authorAci: Self.author.uppercased()), conversation)
            XCTAssertNil(try store.directConversationID(authorAci: Self.other))
            XCTAssertEqual(try Fixture.count(database, "SELECT COUNT(*) FROM conversations", []), 1)
        }
    }

    private func text(_ timestamp: Int64, body: String = "hello") -> NewStory {
        NewStory(timestamp: timestamp, body: body, background: "#3E6B14", font: "display")
    }

    private func withStore(
        clock: StoryStorageClock = StoryStorageClock(StoryStoreViewerTests.now),
        _ body: (MsgrDatabase, StoryStore, String) throws -> Void
    ) throws {
        let root = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
        defer { try? database.close() }
        let conversation = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.author)
        try body(database, StoryStore(database: database, now: { clock.value }), conversation)
    }
}
