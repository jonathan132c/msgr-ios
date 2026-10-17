import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC5: viewing a conversation with unread messages submits no receipt with Read receipts off, and exactly ONE read
/// receipt listing every unread timestamp with it on. Typing indicators are gated the same way; delivery receipts
/// never.
final class ReadReceiptPreferenceTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice, Bob, Bob's conversation with Alice and Alice's three outgoing ids.
    private struct Unread {
        let alice: MessagingParty
        let bob: MessagingParty
        let bobConversation: String
        let sent: [String]
    }

    /// Alice sends three texts that Bob processes (each acknowledged by a delivery receipt).
    private func threeUnread(bobPreferences: PrivacyPreferences) async throws -> Unread {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root, preferences: { bobPreferences })
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        // Bob knows Alice: an accepted chat, not a message request (MSGR-5.7-IOS).
        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        var sent: [String] = []
        for body in ["one", "two", "three"] {
            try await sent.append(alice.sender.sendText(conversationID: conversation, body: body))
            _ = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        }
        XCTAssertEqual(bob.server.requests(bob.putMessages(to: alice.aci)).count, 3, "three delivery receipts")
        XCTAssertEqual(try bob.messages.unreadIncoming(conversationID: bobConversation).count, 3)
        return Unread(alice: alice, bob: bob, bobConversation: bobConversation, sent: sent)
    }

    func testWithReadReceiptsOffViewingSubmitsNothingButClearsUnread() async throws {
        let off = PrivacyPreferences(readReceipts: false, typingIndicators: true)
        let unread = try await threeUnread(bobPreferences: off)
        let (alice, bob, bobConversation) = (unread.alice, unread.bob, unread.bobConversation)

        let submitted = try await ReadReceiptCoordinator(messages: bob.messages, sender: bob.sender)
            .conversationViewed(conversationID: bobConversation)

        XCTAssertEqual(submitted, 0)
        XCTAssertEqual(bob.server.requests(bob.putMessages(to: alice.aci)).count, 3, "a read receipt was submitted")
        XCTAssertTrue(try bob.messages.unreadIncoming(conversationID: bobConversation).isEmpty)
        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT unread_count FROM conversations WHERE id = ?", [
                bobConversation,
            ]),
            0
        )
    }

    func testWithReadReceiptsOnOneReceiptListsEveryUnreadTimestamp() async throws {
        let unread = try await threeUnread(bobPreferences: .defaults)
        let (alice, bob, bobConversation, sent) = (unread.alice, unread.bob, unread.bobConversation, unread.sent)

        let submitted = try await ReadReceiptCoordinator(messages: bob.messages, sender: bob.sender)
            .conversationViewed(conversationID: bobConversation)

        XCTAssertEqual(submitted, 1)
        let batches = try bob.batches(to: alice.aci)
        XCTAssertEqual(batches.count, 4, "exactly one receipt beyond the three delivery receipts")
        let outcome = try await alice.processor.process(MessagingFixture.envelope(batches[3], from: bob))
        XCTAssertEqual(outcome, .applied(.receiptApplied(updated: 3)), "the receipt named all three timestamps")
        for id in sent {
            XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: id) as String?, "read")
        }

        // Viewing again with nothing unread submits nothing more.
        let again = try await ReadReceiptCoordinator(messages: bob.messages, sender: bob.sender)
            .conversationViewed(conversationID: bobConversation)
        XCTAssertEqual(again, 0)
        XCTAssertEqual(try bob.batches(to: alice.aci).count, 4)
    }

    func testTheSenderGatesReadReceiptsAndTypingButNeverDeliveryReceipts() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party(
            "alice",
            in: root,
            preferences: { PrivacyPreferences(readReceipts: false, typingIndicators: false) }
        )
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))

        let read = try await alice.sender.sendReceipt(.read, timestamps: [1], to: bob.aci)
        let typing = try await alice.sender.sendTyping(.started, to: bob.aci)
        XCTAssertFalse(read)
        XCTAssertFalse(typing)
        XCTAssertTrue(alice.server.requests.isEmpty, "a gated send reached the server")

        let delivery = try await alice.sender.sendReceipt(.delivery, timestamps: [1], to: bob.aci)
        XCTAssertTrue(delivery)
        XCTAssertEqual(alice.server.requests(alice.putMessages(to: bob.aci)).count, 1)
    }
}
