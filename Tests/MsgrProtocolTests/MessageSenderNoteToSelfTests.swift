import Foundation
import GRDB
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-4.23-IOS: a text sent into the pinned Note to Self conversation is stored and marked `sent` on this device
/// and never reaches the relay. Before the fix `sendText` resolved a peer first (`recipientAci`, direct conversations
/// only) and threw `.conversationNotFound` before inserting anything, so Note to Self could not send at all.
final class MessageSenderNoteToSelfTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testANoteToSelfTextIsStoredAsSentWithoutAnyRelayRequest() async throws {
        let alice = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        try alice.conversations.ensureNoteToSelf()

        let pendingID = UUID().uuidString.lowercased()
        let id = try await alice.sender.sendText(
            conversationID: ConversationStore.noteToSelfID, body: "milk, eggs", messageID: pendingID
        )
        XCTAssertEqual(id, pendingID, "Note to Self replaced the composer's pending row identity")

        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: id) as String?, "sent")
        XCTAssertEqual(try MessagingFixture.column(alice.database, "direction", messageID: id) as String?, "outgoing")
        let row = try XCTUnwrap(alice.messages.snapshot(conversationID: ConversationStore.noteToSelfID).messages.last)
        XCTAssertEqual(row.id, id)
        XCTAssertEqual(row.body, "milk, eggs")
        XCTAssertEqual(
            alice.server.requests.map(RouteStubURLProtocol.route(of:)),
            [],
            "a Note to Self text reached the relay (no PUT /messages, no GET /keys, no own-device fan-out)"
        )
    }

    func testNoteToSelfTextsKeepIncreasingTimestampsAndCanQuoteEachOther() async throws {
        let alice = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        try alice.conversations.ensureNoteToSelf()
        let note = ConversationStore.noteToSelfID

        let first = try await alice.sender.sendText(conversationID: note, body: "first")
        let reply = try await alice.sender.sendText(conversationID: note, body: "second", quoteMessageID: first)

        let firstAt: Int64 = try XCTUnwrap(MessagingFixture.column(alice.database, "timestamp", messageID: first))
        let replyAt: Int64 = try XCTUnwrap(MessagingFixture.column(alice.database, "timestamp", messageID: reply))
        XCTAssertLessThan(firstAt, replyAt)
        XCTAssertEqual(
            try MessagingFixture.column(alice.database, "quote_timestamp", messageID: reply) as Int64?,
            firstAt
        )
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: reply) as String?, "sent")
        XCTAssertEqual(alice.server.requests.count, 0)
    }

    /// A card with a thumbnail keeps only the local re-sealed copy: nobody will ever fetch an uploaded one, so no
    /// upload-url request and no object-store PUT are made, and the thumbnail is stored even with no server scripted.
    func testANoteToSelfCardKeepsItsThumbnailLocallyWithoutUploadingIt() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        try alice.conversations.ensureNoteToSelf()
        let url = "https://news.example/agreements/okafor"

        let id = try await AttachmentFixture.sender(for: alice, root: root).sendText(
            conversationID: ConversationStore.noteToSelfID,
            body: "Read later: \(url)",
            linkPreview: OutgoingLinkPreview(
                url: url,
                title: "Okafor & Co",
                description: nil,
                image: AttachmentFixture.photo(side: 300)
            )
        )

        let card = try XCTUnwrap(alice.messages.linkPreview(messageID: id))
        XCTAssertEqual(card.url, url)
        XCTAssertEqual(card.thumbnail?.state, .stored, "the Note to Self thumbnail was not kept locally")
        XCTAssertEqual(
            alice.server.requests.map(RouteStubURLProtocol.route(of:)),
            [],
            "a Note to Self card reached the relay or the object store"
        )
    }

    /// The row is written as `sent` in its insert's own transaction: exactly one commit touches `messages`, so the
    /// conversation and chat-list observations fire once and never see it pending.
    func testANoteToSelfTextIsWrittenSentInOneCommit() async throws {
        let alice = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        try alice.conversations.ensureNoteToSelf()
        let observer = MessageCommitCounter()
        alice.database.queue.add(transactionObserver: observer)

        let id = try await alice.sender.sendText(conversationID: ConversationStore.noteToSelfID, body: "one write")

        XCTAssertEqual(observer.commits, 1, "a Note to Self send committed `messages` more than once")
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: id) as String?, "sent")
    }

    func testAMissingConversationIsStillConversationNotFound() async throws {
        let alice = try MessagingFixture.party("alice", in: XCTUnwrap(directory))
        do {
            _ = try await alice.sender.sendText(conversationID: "nope", body: "x")
            XCTFail("a send into a missing conversation succeeded")
        } catch {
            XCTAssertEqual(error, .conversationNotFound)
        }
    }
}

/// Counts the committed transactions that changed the `messages` table.
private final class MessageCommitCounter: TransactionObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    private var count = 0

    var commits: Int {
        lock.withLock { count }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        eventKind.tableName == "messages"
    }

    func databaseDidChange(with _: DatabaseEvent) {
        lock.withLock { changed = true }
    }

    func databaseDidCommit(_: Database) {
        lock.withLock {
            if changed {
                count += 1
            }
            changed = false
        }
    }

    func databaseDidRollback(_: Database) {
        lock.withLock { changed = false }
    }
}
