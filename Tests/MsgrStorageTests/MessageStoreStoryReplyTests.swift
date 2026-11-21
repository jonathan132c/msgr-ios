import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-23.6-IOS: a story reply's and a story reaction's rows. The story they name is resolved in the writing
/// transaction — a text story's first line, Photo / Video by its pointer, nothing when this device never held it — with
/// its expiry, and the conversation snapshot carries that (never an aci) to the screen.
final class MessageStoreStoryReplyTests: XCTestCase {
    private static let mara = "00000000-0000-4000-8000-000000000011"
    private static let story: Int64 = 1_767_303_000_000
    private static let expiry = story + StoryRules.lifetimeMilliseconds

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let root = try Fixture.tempDirectory()
        directory = root
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: root), keychain: Fixture.registeredKeychain())
    }

    override func tearDownWithError() throws {
        try? database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    private func seed(body: String? = nil, pointer: String? = nil, groupId: String? = nil) throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: """
            INSERT INTO stories (authorAci, timestamp, groupId, body, background, font, attachmentJSON, receivedAt,
                                 expiresAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                Self.mara, Self.story, groupId, body, body == nil ? nil : "#3E6B14", body == nil ? nil : "display",
                pointer, Self.story, Self.expiry,
            ])
        }
    }

    private func reply(_ messages: MessageStore) throws -> ConversationMessage {
        let conversation = try messages.storyConversation(authorAci: Self.mara)
        let inserted = try messages.insertOutgoingStoryReply(
            conversationID: conversation, body: "Count me in", timestamp: 9,
            story: InteractionTarget(timestamp: Self.story, authorAci: Self.mara.uppercased())
        )
        return try XCTUnwrap(messages.snapshot(conversationID: conversation).messages.first { $0.id == inserted.id })
    }

    func testAReplyToATextStoryKeepsItsFirstNonBlankLineAndExpiry() throws {
        try seed(body: "\n  First tomatoes of the year. Bring a bag Saturday.  \nCommunity garden")
        let row = try reply(store())
        XCTAssertEqual(row.direction, .outgoing)
        XCTAssertNil(row.status, "pending until the relay accepts it")
        let line = "First tomatoes of the year. Bring a bag Saturday."
        XCTAssertEqual(row.story, StoryReplyPreview(excerpt: .text(line), expiresAt: Self.expiry))
        let aci = try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(db, sql: "SELECT story_author_aci FROM messages WHERE id = ?", arguments: [row.id])
        }
        XCTAssertEqual(aci, Self.mara, "stored lowercased, never on the snapshot")
    }

    func testAPhotoOrVideoStoryReadsByItsPointersContentType() throws {
        try seed(pointer: #"{"contentType":"video/mp4"}"#)
        XCTAssertEqual(try reply(store()).story?.excerpt, .video)
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: #"UPDATE stories SET attachmentJSON = '{"contentType":"image/jpeg"}'"#)
        }
        XCTAssertEqual(try reply(store()).story?.excerpt, .photo)
    }

    func testAStoryThisDeviceNeverHeldHasNoExcerptAndExpiresADayAfterItsTimestamp() throws {
        let row = try reply(store())
        XCTAssertEqual(row.story, StoryReplyPreview(excerpt: nil, expiresAt: Self.expiry))
        XCTAssertTrue(try XCTUnwrap(row.story).isAvailable(at: Self.expiry - 1))
        XCTAssertFalse(try XCTUnwrap(row.story).isAvailable(at: Self.expiry))
    }

    func testTheStoryConversationIsTheExistingOneOrANewAcceptedOne() throws {
        let messages = try store()
        let created = try messages.storyConversation(authorAci: Self.mara)
        XCTAssertEqual(try messages.storyConversation(authorAci: Self.mara.uppercased()), created)
        XCTAssertEqual(try messages.snapshot(conversationID: created).requestState, .accepted)
        XCTAssertThrowsError(try messages.storyConversation(authorAci: "not-an-aci"))
    }

    func testAnIncomingReplyAndAStoryReactionApplyInOneTransactionEach() throws {
        try seed(body: "Seedlings are in.")
        let messages = try store()
        let story = InteractionTarget(timestamp: Self.story, authorAci: Self.mara)
        let peer = "00000000-0000-4000-8000-000000000099"

        let text = try messages.apply(
            .text(timestamp: 10, body: "Count me in", quote: nil, story: story),
            guid: "g1", sourceAci: peer, sourceDeviceId: 1, receivedAt: 11
        )
        guard case let .storedText(textID, conversation) = text else {
            return XCTFail("unexpected \(text)")
        }
        let reaction = try messages.apply(
            .storyReaction(story: story, emoji: "❤️", timestamp: 12),
            guid: "g2", sourceAci: peer, sourceDeviceId: 1, receivedAt: 13
        )
        guard case let .storedStoryReaction(reactionID, reactionConversation) = reaction else {
            return XCTFail("unexpected \(reaction)")
        }
        XCTAssertEqual(reactionConversation, conversation)
        XCTAssertEqual(
            try messages.apply(
                .storyReaction(story: story, emoji: "❤️", timestamp: 12),
                guid: "g2", sourceAci: peer, sourceDeviceId: 1, receivedAt: 13
            ),
            .duplicate
        )

        let rows = try messages.snapshot(conversationID: conversation).messages
        let preview = StoryReplyPreview(excerpt: .text("Seedlings are in."), expiresAt: Self.expiry)
        XCTAssertEqual(rows.first { $0.id == textID }?.story, preview)
        let row = try XCTUnwrap(rows.first { $0.id == reactionID })
        XCTAssertEqual(row.kind, .system)
        XCTAssertEqual(row.systemType, .storyReaction)
        XCTAssertEqual(row.direction, .incoming)
        XCTAssertEqual(row.body, "❤️")
        XCTAssertEqual(rows.count, 2, "a replayed reaction adds no row")
    }

    func testAnOwnStoryReactionIsAnOutgoingStoryReactionRow() throws {
        try seed(body: "Seedlings are in.")
        let messages = try store()
        let conversation = try messages.storyConversation(authorAci: Self.mara)
        let id = try messages.recordOwnStoryReaction(
            conversationID: conversation,
            story: InteractionTarget(timestamp: Self.story, authorAci: Self.mara),
            emoji: "🔥",
            timestamp: 20
        )
        let row = try XCTUnwrap(messages.snapshot(conversationID: conversation).messages.first { $0.id == id })
        XCTAssertEqual(row.systemType, .storyReaction)
        XCTAssertEqual(row.direction, .outgoing)
        XCTAssertEqual(row.body, "🔥")
        XCTAssertThrowsError(try messages.recordOwnStoryReaction(
            conversationID: "missing", story: InteractionTarget(timestamp: 1, authorAci: Self.mara),
            emoji: "🔥", timestamp: 21
        ))
    }

    /// A Story reaction row disappears like the reply beside it: the chat's timer is stored on both directions, an own
    /// one expires `timer` after it was sent and an incoming one `timer` after it is read.
    func testStoryReactionRowsCarryTheConversationsDisappearingTimer() throws {
        try seed(body: "Seedlings are in.")
        let messages = try store()
        let conversation = try messages.storyConversation(authorAci: Self.mara)
        try messages.setLocalTimer(conversationID: conversation, seconds: 30, timestamp: 1)
        let story = InteractionTarget(timestamp: Self.story, authorAci: Self.mara)
        let own = try messages.recordOwnStoryReaction(
            conversationID: conversation, story: story, emoji: "🔥", timestamp: 20000
        )
        let incoming = try messages.apply(
            .storyReaction(story: story, emoji: "❤️", timestamp: 21000),
            guid: "g-timer", sourceAci: Self.mara, sourceDeviceId: 1, receivedAt: 21001
        )
        guard case let .storedStoryReaction(incomingID, incomingConversation) = incoming else {
            return XCTFail("unexpected \(incoming)")
        }
        XCTAssertEqual(incomingConversation, conversation)
        let expiry = { (id: String) throws -> [Int64?] in
            try XCTUnwrap(self.database).queue.read { db in
                let row = try XCTUnwrap(Row.fetchOne(
                    db, sql: "SELECT expire_timer_seconds, expires_at FROM messages WHERE id = ?", arguments: [id]
                ))
                return [row["expire_timer_seconds"], row["expires_at"]]
            }
        }
        XCTAssertEqual(try expiry(own), [30, 50000], "an own reaction expires 30 s after it was sent")
        XCTAssertEqual(try expiry(incomingID), [30, 51000], "a system row is never read: 30 s after its timestamp")
        let unread = try messages.unreadIncoming(conversationID: conversation).map(\.id)
        XCTAssertFalse(unread.contains(incomingID), "no read receipt is ever sent for a Story reaction row")
        _ = try messages.deleteExpired(now: Date(timeIntervalSince1970: 51))
        let left = try messages.snapshot(conversationID: conversation).messages.map(\.id)
        XCTAssertFalse(left.contains(own), "the expiry sweep removes the own reaction")
        XCTAssertFalse(left.contains(incomingID), "and the incoming one")
    }

    /// The reply field's "Reply to <First name>…": a group story's item names its author, not the group.
    func testAGroupStoryItemNamesItsAuthor() throws {
        let database = try XCTUnwrap(database)
        let group = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"
        _ = try GroupStore(database: database).save(GroupRecord(
            id: group, key: nil, revision: 1, name: "Tenants Union",
            members: [GroupMember(aci: Self.mara, role: .member, displayName: "Mara Okafor")]
        ), conversationID: "tenants")
        try seed(body: "Rally", groupId: group)
        let items = try StoryStore(database: database, now: { Self.story }).viewerItems(rowID: "group-tenants")
        XCTAssertEqual(items.map(\.authorName), ["Mara Okafor"])
    }
}
