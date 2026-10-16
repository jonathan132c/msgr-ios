import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.14-IOS: the conversation snapshot's quote-author resolution and its newest-messages window, over a real
/// encrypted temp database.
final class MessageStoreSnapshotTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func requireStore() throws -> MessageStore {
        try XCTUnwrap(store)
    }

    private func peerConversation() throws -> String {
        try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer.uppercased())
    }

    @discardableResult
    private func apply(_ content: IncomingContent) throws -> IncomingApplyOutcome {
        try requireStore().apply(
            content,
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
    }

    /// MSGR-11.14-IOS: a peer-supplied quote naming a third party, with no outgoing row at its timestamp, reads as
    /// `.unknown`, never `.me`.
    func testAQuoteOfAnUnknownAuthorWithNoLocalOutgoingRowIsUnknown() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        try apply(.text(
            timestamp: 5,
            body: "forged",
            quote: QuoteReference(timestamp: 4, authorAci: "00000000-0000-4000-8000-0000000000aa", text: "You said so")
        ))

        let quotes = try store.snapshot(conversationID: conversation).messages.map(\.quote)
        XCTAssertEqual(quotes, [QuotePreview(author: .unknown, text: "You said so")])
    }

    /// MSGR-11.14-IOS: a timestamp matching an INCOMING row does not make a non-peer quote ours.
    func testAQuoteMatchingOnlyAnIncomingRowIsUnknown() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        try apply(.text(timestamp: 1, body: "hello", quote: nil))
        try apply(.text(
            timestamp: 2,
            body: "re hello",
            quote: QuoteReference(timestamp: 1, authorAci: "00000000-0000-4000-8000-0000000000bb", text: "hello")
        ))

        let quotes = try store.snapshot(conversationID: conversation).messages.map(\.quote)
        XCTAssertEqual(quotes, [nil, QuotePreview(author: .unknown, text: "hello")])
    }

    /// MSGR-11.14-IOS: the snapshot is bounded to the newest `limit` messages, still oldest first with timestamp ties
    /// in insertion order.
    func testTheSnapshotCarriesOnlyTheNewestWindowOldestFirst() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        for (timestamp, body) in [(10, "a"), (20, "b"), (30, "c"), (30, "d"), (40, "e")] {
            _ = try store.insertOutgoing(
                conversationID: conversation,
                body: body,
                quote: nil,
                timestamp: Int64(timestamp)
            )
        }

        let window = try XCTUnwrap(database).queue.read { db in
            try MessageStore.fetchSnapshot(db, conversation, limit: 3)
        }
        XCTAssertEqual(window?.messages.map(\.body), ["c", "d", "e"])
        XCTAssertEqual(window?.messages.map(\.timestamp), [30, 30, 40])
        let tie = try XCTUnwrap(database).queue.read { db in
            try MessageStore.fetchSnapshot(db, conversation, limit: 2)
        }
        XCTAssertEqual(tie?.messages.map(\.body), ["d", "e"], "a timestamp tie is not cut in insertion order")
        XCTAssertEqual(try store.snapshot(conversationID: conversation).messages.map(\.body), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(MessageStore.conversationWindow, 1000)
    }

    /// MSGR-5.7-IOS: reactions are read only for the snapshot's loaded window, never the whole conversation; a
    /// reaction on an older, out-of-window message is not fetched, and an empty window issues no query.
    func testReactionsAreFetchedOnlyForTheWindowedMessages() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        let ids = try [Int64(10), 20, 30].map { timestamp in
            try store.insertOutgoing(
                conversationID: conversation,
                body: "m\(timestamp)",
                quote: nil,
                timestamp: timestamp
            )
        }
        for id in ids {
            try store.recordOwnReaction(
                messageID: id,
                emoji: "👍",
                remove: false,
                localAci: "00000000-0000-4000-8000-000000000001",
                at: 50
            )
        }

        let window = try XCTUnwrap(database).queue.read { db in
            try MessageStore.fetchSnapshot(db, conversation, limit: 2)
        }
        let windowed = try XCTUnwrap(window).messages.map(\.id)
        XCTAssertEqual(windowed, Array(ids.suffix(2)))
        let reactions = try XCTUnwrap(database).queue.read { db in
            try MessageStore.fetchReactions(db, messageIDs: windowed)
        }
        XCTAssertEqual(Set(reactions.keys), Set(windowed), "the out-of-window message's reaction is not loaded")
        let none = try XCTUnwrap(database).queue.read { db in try MessageStore.fetchReactions(db, messageIDs: []) }
        XCTAssertTrue(none.isEmpty)
    }
}
