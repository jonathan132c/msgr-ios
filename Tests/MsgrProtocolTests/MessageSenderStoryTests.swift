import Foundation
import GRDB
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-23.6-IOS over two real parties (LibSignalClient sessions, encrypted stores, stub relays, one injected clock):
/// Rose watches Mara's "First tomatoes" story. A reply is exactly ONE 1:1 text with `storyContext` to Mara, a React one
/// `story: true` reaction — byte for byte the docs/content-schema.md vectors — for a group story too, and nothing goes
/// to a group or anyone else; Mara's side stores the reply with her story's excerpt and the reaction as its row.
final class MessageSenderStoryTests: XCTestCase {
    private var directory: URL?
    /// StoriesFixture.now: the vectors' reply timestamp.
    private let clock = TestClock(Date(timeIntervalSince1970: 1_767_312_000))
    private static let mara = StoryReplyVectorTests.mara
    private static let story = StoryReplyVectorTests.storyTimestamp
    private static let tomatoes = "First tomatoes of the year. Bring a bag Saturday."
    private static let expiresAt = story + StoryRules.lifetimeMilliseconds

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Pair {
        let rose: MessagingParty
        let mara: MessagingParty
    }

    /// Rose (the viewer) can reach Mara (the author); both hold Mara's tomatoes story. `directChat` gives Rose an
    /// accepted 1:1 with Mara first (a direct story); without it Mara is only a group author.
    private func pair(directChat: Bool = true) async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        let mara = try MessagingFixture.party("mara", in: root, aci: Self.mara, clock: clock.clock)
        try await MessagingFixture.connect(rose, to: mara, upload: MessagingFixture.publish(mara))
        mara.server.on(mara.putMessages(to: rose.aci), ProtocolFixture.accepted)
        if directChat {
            _ = try rose.conversations.openOrCreateDirectConversation(aci: mara.aci)
        }
        try Self.seedStory(rose.database)
        try Self.seedStory(mara.database)
        return Pair(rose: rose, mara: mara)
    }

    /// Mara's text story, written straight into a store (the author's own copy has no receive path on iOS).
    private static func seedStory(_ database: MsgrDatabase, groupId: String? = nil) throws {
        try database.queue.write { db in
            try db.execute(sql: """
            INSERT INTO stories (authorAci, timestamp, groupId, body, background, font, receivedAt, expiresAt)
            VALUES (?, ?, ?, ?, '#3E6B14', 'display', ?, ?)
            """, arguments: [mara, story, groupId, tomatoes, story, expiresAt])
        }
    }

    /// Mara's plaintext of Rose's last submission, decrypted by hand so the exact bytes can be compared.
    private func plaintext(of pair: Pair) throws -> String {
        let envelope = try MessagingFixture.lastEnvelope(from: pair.rose, to: pair.mara)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: pair.rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: pair.mara.aci, deviceId: 1),
            sessionStore: pair.mara.party.store,
            identityStore: pair.mara.party.store,
            preKeyStore: pair.mara.party.store,
            signedPreKeyStore: pair.mara.party.store,
            kyberPreKeyStore: pair.mara.party.store,
            context: NullContext()
        )
        return try XCTUnwrap(String(bytes: ContentPadding.unpad(padded), encoding: .utf8))
    }

    private func message(_ party: MessagingParty, _ id: String) throws -> ConversationMessage {
        let conversation = try XCTUnwrap(
            MessagingFixture.column(party.database, "conversation_id", messageID: id) as String?
        )
        return try XCTUnwrap(party.messages.snapshot(conversationID: conversation).messages.first { $0.id == id })
    }

    // MARK: - AC1

    func testAReplyIsOneTextToTheAuthorByteIdenticalToTheVectorAndQuotesTheStory() async throws {
        let pair = try await pair()

        let id = try await pair.rose.sender.sendStoryReply(
            authorAci: Self.mara, storyTimestamp: Self.story, body: "Count me in"
        )

        XCTAssertEqual(try pair.rose.batches(to: Self.mara).count, 1, "exactly one envelope to Mara")
        XCTAssertEqual(try plaintext(of: pair), try StoryReplyVectorTests.vector("story-reply").text)
        let row = try message(pair.rose, id)
        XCTAssertEqual(row.direction, .outgoing)
        XCTAssertEqual(row.body, "Count me in")
        XCTAssertEqual(row.status, .sent)
        XCTAssertEqual(row.story, StoryReplyPreview(excerpt: .text(Self.tomatoes), expiresAt: Self.expiresAt))
    }

    // MARK: - AC2

    func testAReactionIsOneStoryReactionToTheAuthorByteIdenticalToTheVector() async throws {
        let pair = try await pair()
        clock.advance(seconds: 1)

        try await pair.rose.sender.sendStoryReaction(authorAci: Self.mara, storyTimestamp: Self.story, emoji: "❤️")

        XCTAssertEqual(try pair.rose.batches(to: Self.mara).count, 1)
        XCTAssertEqual(try plaintext(of: pair), try StoryReplyVectorTests.vector("story-reaction").text)
        let rows = try pair.rose.messages.snapshot(
            conversationID: pair.rose.messages.storyConversation(authorAci: Self.mara)
        ).messages
        XCTAssertEqual(rows.map(\.systemType), [.storyReaction], "You reacted ❤️ to Mara's story")
        XCTAssertEqual(rows.first?.direction, .outgoing)
        XCTAssertEqual(rows.first?.body, "❤️")
    }

    func testReceivedByTheAuthorTheReactionIsAStoryReactionRowInTheOneToOne() async throws {
        let pair = try await pair()

        try await pair.rose.sender.sendStoryReaction(authorAci: Self.mara, storyTimestamp: Self.story, emoji: "❤️")
        let outcome = try await pair.mara.processor.process(
            MessagingFixture.lastEnvelope(from: pair.rose, to: pair.mara)
        )

        guard case let .applied(.storedStoryReaction(id, conversation)) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(try pair.mara.messages.recipientAci(conversationID: conversation), pair.rose.aci)
        let row = try message(pair.mara, id)
        XCTAssertEqual(row.kind, .system)
        XCTAssertEqual(row.systemType, .storyReaction)
        XCTAssertEqual(row.direction, .incoming)
        XCTAssertEqual(row.body, "❤️")
        XCTAssertEqual(row.story, StoryReplyPreview(excerpt: .text(Self.tomatoes), expiresAt: Self.expiresAt))
    }

    func testReactLaughAndFireEachSendExactlyOneStoryReaction() async throws {
        let pair = try await pair()
        for (count, emoji) in ["😂", "🔥"].enumerated() {
            try await pair.rose.sender.sendStoryReaction(authorAci: Self.mara, storyTimestamp: Self.story, emoji: emoji)
            XCTAssertEqual(try pair.rose.batches(to: Self.mara).count, count + 1, emoji)
        }
        XCTAssertEqual(
            try ProtocolFixture.rows(
                pair.rose.database, "SELECT count(*) FROM messages WHERE system_type = 'storyReaction'"
            ),
            2
        )
    }

    // MARK: - AC3 (group story, privacy)

    /// A group story's reply and reaction go 1:1 to the author only: no group submission, nothing to another member.
    func testAGroupStoryReplyIsOneTextToTheAuthorAndNoGroupEnvelope() async throws {
        let pair = try await pair(directChat: false)
        let group = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"
        let other = UUID().uuidString.lowercased()
        _ = try GroupStore(database: pair.rose.database).save(GroupRecord(
            id: group, key: nil, revision: 1, name: "Tenants Union",
            members: [GroupMember(aci: Self.mara, role: .member), GroupMember(aci: other, role: .member)]
        ), conversationID: "tenants")

        try await pair.rose.sender.sendStoryReply(authorAci: Self.mara, storyTimestamp: Self.story, body: "Count me in")
        try await pair.rose.sender.sendStoryReaction(authorAci: Self.mara, storyTimestamp: Self.story, emoji: "🔥")

        let puts = pair.rose.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.hasPrefix("PUT ") }
        XCTAssertEqual(puts, [pair.rose.putMessages(to: Self.mara), pair.rose.putMessages(to: Self.mara)])
        XCTAssertFalse(pair.rose.server.requests.contains { RouteStubURLProtocol.route(of: $0).contains("/groups/") })
        let conversation = try XCTUnwrap(
            StoryStore(database: pair.rose.database).directConversationID(authorAci: Self.mara),
            "the reply opened an accepted 1:1 with the group author"
        )
        XCTAssertEqual(try pair.rose.messages.snapshot(conversationID: conversation).requestState, .accepted)
        XCTAssertEqual(try pair.rose.messages.snapshot(conversationID: "tenants").messages, [])
    }

    func testAPendingOrBlockedAuthorIsRefusedAndNothingIsWrittenOrSent() async throws {
        let pair = try await pair()
        try await pair.rose.database.queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET request_state = 'pending' WHERE recipient_aci = ?",
                arguments: [Self.mara]
            )
        }

        do {
            try await pair.rose.sender.sendStoryReply(authorAci: Self.mara, storyTimestamp: Self.story, body: "hi")
            XCTFail("a reply reached a pending request")
        } catch {
            XCTAssertEqual(error, .conversationNotAccepted)
        }
        do {
            try await pair.rose.sender.sendStoryReaction(authorAci: Self.mara, storyTimestamp: Self.story, emoji: "❤️")
            XCTFail("a reaction reached a pending request")
        } catch {
            XCTAssertEqual(error, .conversationNotAccepted)
        }
        XCTAssertTrue(try pair.rose.batches(to: Self.mara).isEmpty)
        XCTAssertEqual(try ProtocolFixture.rows(pair.rose.database, "SELECT count(*) FROM messages"), 0)
    }

    // MARK: - AC4 (the author's side)

    /// The DOC's vector bytes, received by Mara: her conversation's row carries her own story's excerpt and expiry,
    /// so the screen reads "Your story · First tomatoes…" until it expires and "Story no longer available" after.
    func testTheAuthorStoresTheVectorReplyWithHerStorysExcerptAndExpiry() async throws {
        let pair = try await pair()
        let vector = try StoryReplyVectorTests.vector("story-reply")

        try await pair.rose.sender.submit(encoded: vector.json, timestamp: 1_767_312_000_000, to: Self.mara)
        let outcome = try await pair.mara.processor.process(
            MessagingFixture.lastEnvelope(from: pair.rose, to: pair.mara)
        )

        guard case let .storedText(id, _) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        let row = try message(pair.mara, id)
        XCTAssertEqual(row.body, "Count me in")
        let story = try XCTUnwrap(row.story)
        XCTAssertEqual(story.excerpt, .text(Self.tomatoes))
        XCTAssertTrue(story.isAvailable(at: Self.expiresAt - 1), "still up one millisecond before expiry")
        XCTAssertFalse(story.isAvailable(at: Self.expiresAt), "gone at expiry")
    }

    /// A reply naming a story that is not the receiver's own is kept as a plain text (no quote of another's story).
    func testAStoryContextNamingAnotherAuthorIsKeptAsAPlainText() async throws {
        let pair = try await pair()
        let document = ContentDocument.text(
            timestamp: 5, body: "psst", quote: nil,
            storyContext: ContentDocument.StoryContext(authorAci: UUID().uuidString.lowercased(), timestamp: 1)
        )

        try await pair.rose.sender.submit(encoded: document.encoded(), timestamp: 5, to: Self.mara)
        let outcome = try await pair.mara.processor.process(
            MessagingFixture.lastEnvelope(from: pair.rose, to: pair.mara)
        )

        guard case let .storedText(id, _) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertNil(try message(pair.mara, id).story)
    }
}
