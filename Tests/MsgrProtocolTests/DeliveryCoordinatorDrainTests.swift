import Foundation
import GRDB
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-4.7-IOS live delivery's pull path: `GET /messages` → process → `DELETE /messages/{guid}` over Bob's
/// `RouteStubURLProtocol` server, with real ciphertext from Alice; poison envelopes and transient failures.
final class DeliveryCoordinatorDrainTests: XCTestCase {
    private var directory: URL?
    private var coordinator: DeliveryCoordinator?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        await coordinator?.disconnect()
        coordinator = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Keeps `coordinator` for tearDown, which disconnects it.
    private func track(_ coordinator: DeliveryCoordinator) -> DeliveryCoordinator {
        self.coordinator = coordinator
        return coordinator
    }

    // MARK: - AC3: pages until more == false, one DELETE each, in the relay's (server-timestamp) order

    /// The relay serves a page oldest first by SERVER timestamp; `envelope.timestamp` is the sender's clock and is
    /// never re-sorted on (GroupDrainOrderTests: a group text's client timestamp precedes the sender key it needs).
    /// So a page whose client timestamps run backwards is still processed and acked exactly as served.
    func testDrainPagesUntilMoreIsFalseDeletingEachEnvelopeInServedOrder() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["first", "second", "third"])
        XCTAssertLessThan(sent[0].timestamp, sent[1].timestamp)
        XCTAssertLessThan(sent[1].timestamp, sent[2].timestamp)
        try bob.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page([sent[1], sent[0]], more: true),
            DeliveryFixture.page([sent[2]], more: false)
        )
        for envelope in sent {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let drains = Locked(0)
        let notified = Locked<[String]>([])
        let coordinator = try track(DeliveryFixture.coordinator(
            bob,
            afterDrain: {
                drains.mutate { $0 += 1 }
            },
            onNewText: { id in notified.mutate { $0.append(id) } }
        ))

        let result = try await coordinator.drain()

        XCTAssertEqual(bob.server.requests(DeliveryFixture.getMessages).count, 2, "exactly two GETs")
        XCTAssertEqual(
            DeliveryFixture.deletedGuids(bob),
            [sent[1], sent[0], sent[2]].map(\.guid),
            "one DELETE per envelope, in served order"
        )
        XCTAssertEqual(
            try DeliveryFixture.guidsInInsertOrder(bob.database),
            [sent[1], sent[0], sent[2]].map(\.guid),
            "inserted in served order"
        )
        XCTAssertEqual(result.newTexts.count, 3)
        XCTAssertEqual(notified.value, result.newTexts)
        XCTAssertEqual(drains.value, 1, "afterDrain runs once, after the last page")
    }

    /// MSGR-5.7-IOS AC5: an envelope from a blocked aci that still arrives (sent before the block) is acked with
    /// `DELETE /messages/{guid}` and leaves no message row and no new-text notification.
    func testAnEnvelopeFromABlockedAciIsDeletedWithoutARow() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["blocked"])
        let bobConversation = try bob.conversations.openOrCreateDirectConversation(aci: pair.alice.aci)
        try bob.conversations.setBlocked(true, conversationID: bobConversation)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        bob.server.on(DeliveryFixture.delete(sent[0].guid), ProtocolFixture.accepted)
        let coordinator = try track(DeliveryFixture.coordinator(bob))

        let result = try await coordinator.drain()

        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [sent[0].guid], "acked")
        XCTAssertEqual(try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM messages"), 0)
        XCTAssertEqual(result.newTexts, [])
    }

    func testAFailedDeleteStopsTheDrainWithoutCallingAfterDrain() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["only"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        bob.server.on(DeliveryFixture.delete(sent[0].guid), .transportFailure)
        let drains = Locked(0)
        let coordinator = try track(DeliveryFixture.coordinator(bob, afterDrain: { drains.mutate { $0 += 1 } }))

        do {
            try await coordinator.drain()
            XCTFail("the drain finished despite a failed DELETE")
        } catch {
            XCTAssertEqual(error, .network)
        }
        XCTAssertEqual(drains.value, 0)
        XCTAssertTrue(try bob.messages.isProcessed(guid: sent[0].guid), "the next drain sees a duplicate, then deletes")
    }

    // MARK: - MSGR-11.16-IOS: a budgeted drain stops between envelopes

    func testABudgetedDrainStopsBetweenEnvelopesOnceItsTimeIsUpWithoutCallingAfterDrain() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["first", "second", "third"])
        try bob.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page([sent[0], sent[1]], more: true),
            DeliveryFixture.page([sent[2]], more: false)
        )
        for envelope in sent {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let now = Locked(Date(timeIntervalSince1970: 1_000_000))
        let drains = Locked(0)
        let coordinator = try track(DeliveryFixture.coordinator(
            bob,
            clock: PreKeyClock { now.value },
            afterDrain: { drains.mutate { $0 += 1 } },
            // The first stored text takes the drain past its 20 s budget.
            onNewText: { _ in now.mutate { $0.addTimeInterval(60) } }
        ))

        let result = try await coordinator.drain(budget: .seconds(20))

        XCTAssertEqual(result.newTexts.count, 1, "only the envelope in hand when time ran out was stored")
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [sent[0].guid], "what was stored was still deleted")
        XCTAssertEqual(bob.server.requests(DeliveryFixture.getMessages).count, 1, "no further page was fetched")
        XCTAssertEqual(drains.value, 0, "a drain cut short skips afterDrain")
        XCTAssertFalse(try bob.messages.isProcessed(guid: sent[1].guid), "the rest stays queued for the next drain")
    }

    func testStopDrainEndsTheDrainInFlightAndTheNextDrainRunsToTheEnd() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["first", "second"])
        try bob.server.on(
            DeliveryFixture.getMessages,
            DeliveryFixture.page([sent[0], sent[1]], more: false),
            DeliveryFixture.page([sent[1]], more: false)
        )
        for envelope in sent {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let drains = Locked(0)
        let stopper = Locked<DeliveryCoordinator?>(nil)
        let stopOnce = Locked(true)
        let coordinator = try track(DeliveryFixture.coordinator(
            bob,
            afterDrain: { drains.mutate { $0 += 1 } },
            onNewText: { _ in
                var first = false
                stopOnce.mutate {
                    first = $0
                    $0 = false
                }
                if first {
                    await stopper.value?.stopDrain()
                }
            }
        ))
        stopper.mutate { $0 = coordinator }

        let stopped = try await coordinator.drain()

        XCTAssertEqual(stopped.newTexts.count, 1, "stopDrain ended the drain after the envelope in hand")
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [sent[0].guid])
        XCTAssertEqual(drains.value, 0, "a stopped drain skips afterDrain")

        let next = try await coordinator.drain()

        XCTAssertEqual(next.newTexts.count, 1, "a new drain does not inherit the stopped one's deadline")
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), sent.map(\.guid))
        XCTAssertEqual(drains.value, 1, "the full drain runs afterDrain")
        stopper.mutate { $0 = nil }
    }

    func testStopDrainWithNoDrainInFlightDoesNotStopTheNextOne() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["only"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        bob.server.on(DeliveryFixture.delete(sent[0].guid), ProtocolFixture.accepted)
        let coordinator = try track(DeliveryFixture.coordinator(bob))

        await coordinator.stopDrain()
        let result = try await coordinator.drain()

        XCTAssertEqual(result.newTexts.count, 1)
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [sent[0].guid])
    }

    // MARK: - AC5: a poison envelope never blocks the queue

    func testPoisonEnvelopesAreAckedAndTheQueueContinues() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let (alice, bob) = (pair.alice, pair.bob)
        let validBatch = try await DeliveryFixture.envelopes(pair, ["after the poison"])
        let valid = try XCTUnwrap(validBatch.first)
        let undecryptable = IncomingEnvelope(
            guid: "g-garbage",
            type: "ciphertext",
            sourceAci: alice.aci,
            sourceDeviceId: alice.deviceId,
            timestamp: valid.timestamp - 2,
            content: Data(repeating: 9, count: 80)
        )
        let call = IncomingEnvelope(
            guid: "g-call",
            type: "call",
            sourceAci: alice.aci,
            sourceDeviceId: alice.deviceId,
            timestamp: valid.timestamp - 1,
            content: Data([1])
        )
        // The relay serves the two poison envelopes ahead of the valid one (its server order); the drain keeps it.
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([undecryptable, call, valid], more: false))
        for envelope in [undecryptable, call, valid] {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let coordinator = try track(DeliveryFixture.coordinator(bob))

        let result = try await coordinator.drain()

        XCTAssertEqual(
            DeliveryFixture.deletedGuids(bob),
            ["g-garbage", "g-call", valid.guid],
            "every envelope was deleted"
        )
        XCTAssertEqual(try DeliveryFixture.guidsInInsertOrder(bob.database), ["g-garbage", valid.guid])
        let conversation = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let rows = try bob.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(rows.map(\.systemType), [.undecryptable, nil])
        XCTAssertEqual(rows.last?.body, "after the poison", "the next envelope was processed normally")
        XCTAssertEqual(result.newTexts.count, 1)
        XCTAssertTrue(try bob.messages.isProcessed(guid: "g-call"), "an unknown type is recorded, so never retried")
    }

    func testHandleSaysRetryLaterForATransientFailureAndNeverRecordsIt() async throws {
        let root = try XCTUnwrap(directory)
        let bob = try MessagingFixture.party("bob", in: root)
        let coordinator = try track(DeliveryFixture.coordinator(bob))
        // A database that cannot be read the processed_envelopes check from: a transient storage failure.
        try await bob.database.queue.write { db in try db.execute(sql: "DROP TABLE processed_envelopes") }
        let envelope = IncomingEnvelope(
            guid: "g-later",
            type: "ciphertext",
            sourceAci: UUID().uuidString.lowercased(),
            sourceDeviceId: 1,
            timestamp: 1,
            content: Data([1])
        )

        let decision = await coordinator.handle(envelope)

        XCTAssertEqual(decision, .retryLater, "a storage failure is never acked")
    }
}
