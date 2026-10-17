import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS AC4, the compatibility half: once a sender carries a profile key, the existing encrypted text, the
/// delivery-receipt acknowledgement and attachment documents (MSGR-5.5's `content-document-attachment` shape, which
/// this build does not render yet) still travel through the real LibSignalClient session and `EnvelopeProcessor`.
/// Pinned by the contract record `contracts/msgr-2-9-ios.yaml` (`content-profile-key`, `profile-cipher-v1`).
final class ProfileKeyCompatibilityTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Pair {
        let alice: MessagingParty
        let bob: MessagingParty
        let key: Data
    }

    /// Alice (holding a profile key) and Bob (keyless, build 8) with an established session both ways.
    private func pair() async throws -> Pair {
        let root = try XCTUnwrap(directory)
        let keyBox = Locked<Data?>(nil)
        let alice = try MessagingFixture.party("alice", in: root, localProfileKey: { keyBox.value })
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let key = try ProfileStore(database: alice.database).ensureLocalProfileKey()
        keyBox.mutate { $0 = key }
        return Pair(alice: alice, bob: bob, key: key)
    }

    func testAKeyedTextIsStillAcknowledgedAndEndsDeliveredOnBothSides() async throws {
        let pair = try await pair()
        let (alice, bob, key) = (pair.alice, pair.bob, pair.key)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let sentID = try await alice.sender.sendText(conversationID: conversation, body: "hello")
        // Bob already has the chat, so Alice's text is not a message request (MSGR-5.7-IOS holds a request's receipt).
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)

        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedText(bobMessageID, receipt) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(receipt, .sent, "the keyed text was not acknowledged")
        XCTAssertEqual(try MessagingFixture.column(bob.database, "body", messageID: bobMessageID) as String?, "hello")
        XCTAssertEqual(try PeerProfileStore(database: bob.database).profile(aci: alice.aci)?.profileKey, key)

        let receiptOutcome = try await alice.processor.process(MessagingFixture.lastEnvelope(from: bob, to: alice))
        XCTAssertEqual(receiptOutcome, .applied(.receiptApplied(updated: 1)))
        XCTAssertEqual(
            try MessagingFixture.column(alice.database, "status", messageID: sentID) as String?,
            "delivered",
            "the acknowledgement of a keyed text no longer reaches the sender"
        )
    }

    func testAnAttachmentDocumentCarryingAProfileKeyIsKeptAsARowNeverLostOrFailed() async throws {
        let pair = try await pair()
        let (alice, bob, key) = (pair.alice, pair.bob, pair.key)
        let timestamp: Int64 = 1_800_000_000_123
        let pointer = #"{"attachmentId":"att-1","contentType":"image/jpeg","digest":"AAAA","fileName":"a.jpg","#
            + #""height":1,"key":"AAAA","nonce":"AAAA","size":10,"viewOnce":false,"width":1}"#
        let document = #"{"attachments":[\#(pointer)],"kind":"attachment","profileKey":""#
            + key.base64EncodedString() + #"","timestamp":\#(timestamp),"v":1}"#
        try await alice.sender.submit(encoded: Data(document.utf8), timestamp: timestamp, to: bob.aci)

        let envelope = try MessagingFixture.lastEnvelope(from: alice, to: bob)
        let outcome = try await bob.processor.process(envelope)
        guard case let .applied(.storedUnsupported(rowID)) = outcome else {
            return XCTFail("an attachment document was not kept: \(outcome)")
        }
        XCTAssertEqual(try MessagingFixture.column(bob.database, "timestamp", messageID: rowID) as Int64?, timestamp)
        let replay = try await bob.processor.process(envelope)
        XCTAssertEqual(replay, .duplicate, "the envelope was not recorded for its ack")

        // A text after it still decrypts on the same session: the attachment cost nothing downstream.
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        try await alice.sender.sendText(conversationID: conversation, body: "after")
        guard case .storedText = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        else {
            return XCTFail("the session broke after an attachment document")
        }
    }
}
