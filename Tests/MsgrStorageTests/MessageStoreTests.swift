import Foundation
import GRDB
import LibSignalClient
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.6-IOS: the conversation screen's and the message pipeline's store over a real encrypted temp database.
final class MessageStoreTests: XCTestCase {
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

    private func status(_ id: String) throws -> String? {
        try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM messages WHERE id = ?", arguments: [id])
        }
    }

    @discardableResult
    private func apply(_ content: IncomingContent, guid: String = UUID().uuidString) throws -> IncomingApplyOutcome {
        try requireStore().apply(content, guid: guid, sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 1000)
    }

    // MARK: - Outgoing

    func testAnOutgoingTextIsPendingUntilSentAndReceiptsOnlyMoveItForward() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        let id = try store.insertOutgoing(conversationID: conversation, body: "hi", quote: nil, timestamp: 50)
        XCTAssertNil(try status(id), "pending is NULL")

        try store.markSent(messageID: id)
        XCTAssertEqual(try status(id), "sent")
        XCTAssertEqual(try apply(.receipt(.read, timestamps: [50])), .receiptApplied(updated: 1))
        XCTAssertEqual(try status(id), "read")
        XCTAssertEqual(try apply(.receipt(.delivery, timestamps: [50])), .receiptApplied(updated: 0))
        XCTAssertEqual(try status(id), "read", "a late delivery receipt moved a read message back")
        try store.markSent(messageID: id)
        XCTAssertEqual(try status(id), "read")
    }

    func testAReceiptOnlyMatchesOutgoingRowsOfTheSendersConversation() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        let other = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: UUID().uuidString)
        let mine = try store.insertOutgoing(conversationID: conversation, body: "a", quote: nil, timestamp: 70)
        let elsewhere = try store.insertOutgoing(conversationID: other, body: "b", quote: nil, timestamp: 70)
        try apply(.text(timestamp: 70, body: "same time, incoming", quote: nil))

        XCTAssertEqual(try apply(.receipt(.delivery, timestamps: [70, 71])), .receiptApplied(updated: 1))
        XCTAssertEqual(try status(mine), "delivered")
        XCTAssertNil(try status(elsewhere))
        let incoming = try store.unreadIncoming(conversationID: conversation)
        XCTAssertEqual(incoming.count, 1)
        XCTAssertNil(try status(XCTUnwrap(incoming.first).id), "a receipt touched an incoming row")
    }

    func testSendingToAMissingOrPeerlessConversationIsConversationNotFound() throws {
        let store = try requireStore()
        try XCTUnwrap(conversations).ensureNoteToSelf()
        XCTAssertThrowsError(try store.recipientAci(conversationID: ConversationStore.noteToSelfID)) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertThrowsError(try store.insertOutgoing(conversationID: "nope", body: "x", quote: nil, timestamp: 1)) {
            XCTAssertEqual($0 as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertThrowsError(try store.markSent(messageID: "nope")) {
            XCTAssertEqual($0 as? MsgrStorageError, .messageNotFound)
        }
        XCTAssertEqual(try store.recipientAci(conversationID: peerConversation()), Self.peer)
    }

    // MARK: - Incoming

    func testAnIncomingTextCreatesTheConversationBumpsUnreadAndClearsTyping() throws {
        let store = try requireStore()
        let stranger = UUID().uuidString.lowercased()
        let outcome = try store.apply(
            .text(timestamp: 10, body: "hello", quote: nil),
            guid: "g",
            sourceAci: stranger,
            sourceDeviceId: 3,
            receivedAt: 11
        )
        guard case let .storedText(id, conversation) = outcome else { return XCTFail("unexpected \(outcome)") }
        XCTAssertEqual(try store.recipientAci(conversationID: conversation), stranger)

        try store.apply(.typing(started: true), guid: "t", sourceAci: stranger, sourceDeviceId: 3, receivedAt: 12)
        XCTAssertEqual(try store.snapshot(conversationID: conversation).typingSince, 12)
        try store.apply(
            .text(timestamp: 13, body: "again", quote: nil),
            guid: "g2",
            sourceAci: stranger,
            sourceDeviceId: 3,
            receivedAt: 14
        )

        let snapshot = try store.snapshot(conversationID: conversation)
        XCTAssertNil(snapshot.typingSince)
        XCTAssertEqual(snapshot.messages.map(\.body), ["hello", "again"])
        XCTAssertEqual(snapshot.messages.map(\.direction), [.incoming, .incoming])
        XCTAssertEqual(snapshot.messages.first?.id, id)
        let unread = try XCTUnwrap(database).queue.read { db in
            try Int.fetchOne(db, sql: "SELECT unread_count FROM conversations WHERE id = ?", arguments: [conversation])
        }
        XCTAssertEqual(unread, 2)
    }

    func testReceiptsAndTypingFromAnUnknownSenderOnlyRecordTheGuid() throws {
        let store = try requireStore()
        let unknown = UUID().uuidString
        for (index, content) in [IncomingContent.receipt(.read, timestamps: [1]), .typing(started: true)].enumerated() {
            let outcome = try store.apply(
                content,
                guid: "u\(index)",
                sourceAci: unknown,
                sourceDeviceId: 1,
                receivedAt: 1
            )
            XCTAssertEqual(outcome, .ignored)
            XCTAssertTrue(try store.isProcessed(guid: "u\(index)"))
        }
        let conversationCount = try XCTUnwrap(database).queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM conversations")
        }
        XCTAssertEqual(conversationCount, 0)
    }

    func testAnUnsupportedDocumentIsKeptAsASystemRow() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        guard case .storedUnsupported = try apply(.unsupported(timestamp: 77)) else { return XCTFail("not stored") }

        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.kind, .system)
        XCTAssertEqual(message.systemType, .unsupported)
        XCTAssertEqual(message.timestamp, 77)
        XCTAssertTrue(try store.unreadIncoming(conversationID: conversation).isEmpty, "a system row is never unread")
    }

    func testMarkReadClearsUnreadAndDeliveredOnlyLiftsUnacknowledgedRows() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        guard case let .storedText(first, _) = try apply(.text(timestamp: 1, body: "a", quote: nil)),
              case let .storedText(second, _) = try apply(.text(timestamp: 2, body: "b", quote: nil))
        else { return XCTFail("not stored") }

        try store.markIncomingDelivered(messageIDs: [first])
        XCTAssertEqual(try status(first), "delivered")
        XCTAssertEqual(try store.unreadIncoming(conversationID: conversation).map(\.timestamp), [1, 2])
        XCTAssertEqual(try store.unreadIncoming(conversationID: conversation).map(\.senderAci), [Self.peer, Self.peer])

        try store.markRead(conversationID: conversation, messageIDs: [first, second])
        XCTAssertEqual(try status(first), "read")
        XCTAssertTrue(try store.unreadIncoming(conversationID: conversation).isEmpty)
        try store.markIncomingDelivered(messageIDs: [second])
        XCTAssertEqual(try status(second), "read", "delivered moved a read row back")
    }

    func testQuotesResolveTheirAuthorWithoutExposingAnAci() throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        guard case let .storedText(question, _) = try apply(.text(timestamp: 1, body: "Q?", quote: nil)) else {
            return XCTFail("not stored")
        }
        let reference = try store.quoteReference(messageID: question)
        XCTAssertEqual(reference, QuoteReference(timestamp: 1, authorAci: Self.peer, text: "Q?"))
        let answer = try store.insertOutgoing(conversationID: conversation, body: "A", quote: reference, timestamp: 2)
        XCTAssertNil(try store.quoteReference(messageID: answer).authorAci, "our own message has no author aci")
        try apply(.text(
            timestamp: 3,
            body: "re A",
            quote: QuoteReference(timestamp: 2, authorAci: "00000000-0000-4000-8000-000000000001", text: "A")
        ))

        let quotes = try store.snapshot(conversationID: conversation).messages.map(\.quote)
        XCTAssertEqual(quotes, [nil, QuotePreview(author: .peer, text: "Q?"), QuotePreview(author: .me, text: "A")])
    }

    // MARK: - Observation

    /// The stream emits the conversation, then again after a write from another thread — awaited on the snapshot
    /// itself, bounded at 1 s.
    func testTheConversationStreamEmitsAgainAfterABackgroundApply() async throws {
        let store = try requireStore()
        let conversation = try peerConversation()
        let initial = expectation(description: "initial empty snapshot")
        let updated = expectation(description: "snapshot carrying the background apply")
        let stream = store.conversation(conversation)
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                if !sawInitial, snapshot.messages.isEmpty {
                    sawInitial = true
                    initial.fulfill()
                } else if snapshot.messages.map(\.body) == ["live"] {
                    updated.fulfill()
                    return
                }
            }
        }
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 1)

        let peer = Self.peer
        DispatchQueue.global().async {
            _ = try? store.apply(
                .text(timestamp: 5, body: "live", quote: nil),
                guid: "live",
                sourceAci: peer,
                sourceDeviceId: 1,
                receivedAt: 6
            )
        }

        await fulfillment(of: [updated], timeout: 1)
    }

    // MARK: - Sessions

    func testActiveSessionDeviceIdsAndArchiveSession() throws {
        let root = try XCTUnwrap(directory)
        let alice = try Fixture.party(name: "alice", in: root)
        let bob = try Fixture.party(name: "bob", in: root)
        let context = NullContext()
        let preKey = PrivateKey.generate()
        let signed = PrivateKey.generate()
        let kyber = KEMKeyPair.generate()
        let bundle = try PreKeyBundle(
            registrationId: bob.registrationId,
            deviceId: 1,
            prekeyId: 1,
            prekey: preKey.publicKey,
            signedPrekeyId: 1,
            signedPrekey: signed.publicKey,
            signedPrekeySignature: bob.identity.privateKey.generateSignature(message: signed.publicKey.serialize()),
            identity: bob.identity.identityKey,
            kyberPrekeyId: 1,
            kyberPrekey: kyber.publicKey,
            kyberPrekeySignature: bob.identity.privateKey.generateSignature(message: kyber.publicKey.serialize())
        )
        XCTAssertEqual(try alice.store.activeSessionDeviceIds(for: "bob"), [])

        try processPreKeyBundle(
            bundle,
            for: bob.address,
            ourAddress: alice.address,
            sessionStore: alice.store,
            identityStore: alice.store,
            context: context
        )
        XCTAssertEqual(try alice.store.activeSessionDeviceIds(for: "bob"), [1])

        try alice.store.archiveSession(for: bob.address)
        XCTAssertEqual(try alice.store.activeSessionDeviceIds(for: "bob"), [], "an archived session is not active")
        XCTAssertNotNil(try alice.store.loadSession(for: bob.address, context: context), "archiving keeps the record")
        try alice.store.archiveSession(for: ProtocolAddress(name: "nobody", deviceId: 1))
    }
}
