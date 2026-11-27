import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-19.5-IOS: the SIGNAL behind reaction notifications, over Bob's real pull path with Alice's real ciphertext —
/// `onReaction` is called once for Alice's reaction to Bob's OWN message (after commit, before the ack), never for her
/// reaction to her own message or a removal, and none of them keeps the relay's generic alert (`storedUnannounced`).
/// Red before the fix: `onReaction` did not exist and every applied reaction was stored unannounced.
final class DeliveryCoordinatorReactionTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice's reaction document to `target` as the envelope the relay delivers to Bob.
    private func reaction(
        _ pair: DeliveryPair,
        to target: ContentDocument.Target,
        remove: Bool = false,
        at timestamp: Int64
    ) async throws -> IncomingEnvelope {
        let document = ContentDocument.reaction(timestamp: timestamp, target: target, emoji: "👍", remove: remove)
        try await pair.alice.sender.submit(encoded: document.encoded(), timestamp: timestamp, to: pair.bob.aci)
        let batch = try XCTUnwrap(pair.alice.batches(to: pair.bob.aci).last)
        return try MessagingFixture.envelope(batch, from: pair.alice, toDevice: pair.bob.deviceId)
    }

    private func drain(
        _ envelopes: [IncomingEnvelope],
        on bob: MessagingParty,
        recording notices: Locked<[ReactionNotice]>
    ) async throws -> DrainResult {
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(envelopes, more: false))
        for envelope in envelopes {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let coordinator = DeliveryCoordinator(
            processor: bob.processor, messages: bob.messages, client: bob.server.client,
            onReaction: { notice in notices.mutate { $0.append(notice) } }
        )
        return try await coordinator.drain()
    }

    func testAReactionToTheUsersOwnMessageIsHandedToOnReactionAndAnnounceFree() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        let own = try bob.messages.insertOutgoing(
            conversationID: conversation, body: "See you", quote: nil, timestamp: 5000
        )
        let target = ContentDocument.Target(timestamp: 5000, authorAci: bob.aci)
        let envelope = try await reaction(pair, to: target, at: 6000)
        let notices = Locked<[ReactionNotice]>([])

        let result = try await drain([envelope], on: bob, recording: notices)

        XCTAssertEqual(notices.value, [ReactionNotice(messageID: own, reactorAci: pair.alice.aci, reactedAt: 6000)])
        XCTAssertEqual(result, DrainResult(newTexts: [], completed: true, storedUnannounced: false))
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [envelope.guid], "acked once, after commit")
    }

    /// AC5: Alice reacting to HER OWN message (authored by the reactor, not this account) owes Bob nothing.
    func testAReactionToThePeersOwnMessageRaisesNothing() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        // Alice's own message, as Bob stored it.
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        try bob.conversations.insertMessage(NewMessage(
            id: UUID().uuidString.lowercased(), conversationID: conversation, timestamp: 5000, body: "Mine",
            direction: .incoming
        ))
        let notices = Locked<[ReactionNotice]>([])
        let target = ContentDocument.Target(timestamp: 5000, authorAci: pair.alice.aci)
        let envelope = try await reaction(pair, to: target, at: 6000)

        let result = try await drain([envelope], on: bob, recording: notices)

        XCTAssertEqual(notices.value, [], "a reaction to the peer's own message notified")
        XCTAssertEqual(result, DrainResult(newTexts: [], completed: true, storedUnannounced: false))
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM reactions"), 1, "still applied")
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM reaction_notifications"), 0)
    }

    /// Taking a reaction back never notifies.
    func testARemovedReactionRaisesNothing() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        try bob.messages.insertOutgoing(conversationID: conversation, body: "See you", quote: nil, timestamp: 5000)
        let target = ContentDocument.Target(timestamp: 5000, authorAci: bob.aci)
        let envelope = try await reaction(pair, to: target, remove: true, at: 6000)
        let notices = Locked<[ReactionNotice]>([])

        let result = try await drain([envelope], on: bob, recording: notices)

        XCTAssertEqual(notices.value, [])
        XCTAssertFalse(result.storedUnannounced)
    }
}
