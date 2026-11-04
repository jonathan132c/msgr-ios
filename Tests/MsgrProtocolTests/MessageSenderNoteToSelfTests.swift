import Foundation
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

        let id = try await alice.sender.sendText(conversationID: ConversationStore.noteToSelfID, body: "milk, eggs")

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
