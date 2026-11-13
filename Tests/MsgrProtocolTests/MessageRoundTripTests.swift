import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC1: A sends "hello" through `MessageSender` against a stub that captures `PUT /messages/{B}`; the captured
/// envelope goes to B's `EnvelopeProcessor`, B's delivery receipt (captured on B's stub) goes to A's processor.
final class MessageRoundTripTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testHelloRoundTripsAsCiphertextAndEndsDeliveredOnBothSides() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)

        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        // Bob knows Alice: an accepted chat, so his delivery receipt is not held (MSGR-5.7-IOS).
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        // MSGR-21.2-IOS: storage and receipt updates keep the identity already displayed by the composer.
        let pendingID = UUID().uuidString.lowercased()
        let sentID = try await alice.sender.sendText(
            conversationID: conversation, body: "hello", messageID: pendingID
        )
        XCTAssertEqual(sentID, pendingID)

        // The server saw only ciphertext: one prekey message for Bob's one device, without the plaintext bytes.
        let batch = try XCTUnwrap(alice.batches(to: bob.aci).first)
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [1])
        XCTAssertEqual(batch.messages.map(\.type), ["prekey"])
        XCTAssertEqual(batch.messages.first?.destinationRegistrationId, try bob.registrationId)
        for message in batch.messages {
            XCTAssertNil(message.content.range(of: Data("hello".utf8)), "the plaintext reached the server")
        }
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: sentID) as String?, "sent")

        // Bob decrypts, stores and acknowledges.
        let outcome = try await bob.processor.process(MessagingFixture.envelope(batch, from: alice))
        guard case let .storedText(bobMessageID, receiptSent) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(receiptSent, .sent)
        XCTAssertEqual(try MessagingFixture.column(bob.database, "body", messageID: bobMessageID) as String?, "hello")
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "direction", messageID: bobMessageID) as String?,
            "incoming"
        )
        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "timestamp", messageID: bobMessageID) as Int64?,
            batch.timestamp
        )

        // Bob's delivery receipt is ciphertext on the established session, naming the message's timestamp.
        let receiptBatch = try XCTUnwrap(bob.batches(to: alice.aci).first)
        XCTAssertEqual(receiptBatch.messages.map(\.type), ["ciphertext"])
        let receiptOutcome = try await alice.processor.process(MessagingFixture.envelope(receiptBatch, from: bob))
        XCTAssertEqual(receiptOutcome, .applied(.receiptApplied(updated: 1)))

        XCTAssertEqual(
            try MessagingFixture.column(bob.database, "status", messageID: bobMessageID) as String?,
            "delivered",
            "Bob's row records that its delivery receipt was submitted"
        )
        XCTAssertEqual(
            try MessagingFixture.column(alice.database, "status", messageID: sentID) as String?,
            "delivered",
            "Alice's row is delivered once Bob's receipt was processed"
        )
    }

    func testAQuotedReplyCarriesTheQuoteAndResolvesItsAuthorOnBothSides() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)

        try await alice.sender.sendText(conversationID: conversation, body: "Did the draft come through?")
        guard case let .storedText(question, _) = try await bob.processor.process(
            MessagingFixture.lastEnvelope(from: alice, to: bob)
        ) else { return XCTFail("the question was not stored") }

        // Bob replies quoting Alice's message; his send reuses the session Alice's prekey message started.
        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        try await bob.sender.sendText(conversationID: bobConversation, body: "Yes", quoteMessageID: question)
        let reply = try MessagingFixture.lastEnvelope(from: bob, to: alice)
        XCTAssertEqual(reply.type, "ciphertext")
        _ = try await alice.processor.process(reply)

        let bobView = try bob.messages.snapshot(conversationID: bobConversation)
        XCTAssertEqual(bobView.messages.last?.quote, QuotePreview(author: .peer, text: "Did the draft come through?"))
        let aliceView = try alice.messages.snapshot(conversationID: conversation)
        XCTAssertEqual(aliceView.messages.last?.body, "Yes")
        XCTAssertEqual(aliceView.messages.last?.quote, QuotePreview(author: .me, text: "Did the draft come through?"))
    }
}
