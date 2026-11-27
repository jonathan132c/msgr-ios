import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-4.24-IOS: the SIGNAL behind the Notification Service Extension's silent completion. "Stored no new text" is not
/// "nothing new": a drain cut short, one that left an envelope to the app, or one that stored an Undecryptable row also
/// stores no text, yet the relay's alert must stand for it. `DrainResult.completed` / `storedUnannounced` carry the
/// difference, over Bob's real pull path with Alice's real ciphertext. (Red before the fix: neither field existed.)
final class DeliveryCoordinatorCompletionTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func accept(_ envelopes: [IncomingEnvelope], on bob: MessagingParty) {
        for envelope in envelopes {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
    }

    // MARK: - completed

    func testAFullDrainOfTextsIsCompletedWithNothingUnannounced() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["one", "two"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        accept(sent, on: bob)

        let result = try await DeliveryFixture.coordinator(bob).drain()

        XCTAssertEqual(result.newTexts.count, 2)
        XCTAssertTrue(result.completed)
        XCTAssertFalse(result.storedUnannounced)
    }

    func testAnEmptyMailboxIsACompletedDrainWithNothingNew() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([], more: false))

        let result = try await DeliveryFixture.coordinator(bob).drain()

        XCTAssertEqual(result, DrainResult(newTexts: [], completed: true, storedUnannounced: false))
    }

    /// The other process already stored the envelope: a duplicate here is acked and announces nothing new.
    func testADrainOfOnlyDuplicatesIsCompletedWithNothingUnannounced() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["stored by the other process"])
        try bob.messages.markProcessed(guid: sent[0].guid, receivedAt: 1)
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        accept(sent, on: bob)

        let result = try await DeliveryFixture.coordinator(bob).drain()

        XCTAssertEqual(result, DrainResult(newTexts: [], completed: true, storedUnannounced: false))
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [sent[0].guid], "the duplicate is still acked")
    }

    /// Timer expiry's analogue: the budget runs out after the first envelope; the rest stays queued.
    func testADrainCutShortByItsBudgetIsNotCompleted() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["first", "second"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        accept(sent, on: bob)
        let now = Locked(Date(timeIntervalSince1970: 1_000_000))
        let coordinator = try DeliveryFixture.coordinator(
            bob,
            clock: PreKeyClock { now.value },
            onNewText: { _ in now.mutate { $0.addTimeInterval(60) } }
        )

        let result = try await coordinator.drain(budget: .seconds(20))

        XCTAssertEqual(result.newTexts.count, 1)
        XCTAssertFalse(result.completed, "a drain cut short never reads as complete")
    }

    /// An explicit stop, distinct from the budget: `stopDrain()` after the first envelope.
    func testAStoppedDrainIsNotCompleted() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["first", "second"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        accept(sent, on: bob)
        let stopper = Locked<DeliveryCoordinator?>(nil)
        let coordinator = try DeliveryFixture.coordinator(bob, onNewText: { _ in await stopper.value?.stopDrain() })
        stopper.mutate { $0 = coordinator }

        let result = try await coordinator.drain()
        stopper.mutate { $0 = nil }

        XCTAssertEqual(result.newTexts.count, 1)
        XCTAssertFalse(result.completed, "a stopped drain never reads as complete")
    }

    /// An envelope left for the app (a call, an own-device sync) means the drain is not complete.
    func testADrainThatDeferredAnEnvelopeIsNotCompleted() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["left for the app"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        let deferred = sent[0].guid
        let coordinator = DeliveryCoordinator(
            processor: bob.processor,
            messages: bob.messages,
            client: bob.server.client,
            deferEnvelope: { $0.guid == deferred }
        )

        let result = try await coordinator.drain()

        XCTAssertEqual(result.newTexts, [])
        XCTAssertFalse(result.completed, "a deferred envelope keeps the drain incomplete")
    }

    // MARK: - storedUnannounced

    /// A decrypt failure stores an Undecryptable row and acks it: no text, but not "nothing new".
    func testAnUndecryptableEnvelopeIsStoredUnannounced() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let garbage = IncomingEnvelope(
            guid: "g-garbage",
            type: "ciphertext",
            sourceAci: pair.alice.aci,
            sourceDeviceId: pair.alice.deviceId,
            timestamp: 1,
            content: Data(repeating: 9, count: 80)
        )
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([garbage], more: false))
        accept([garbage], on: bob)

        let result = try await DeliveryFixture.coordinator(bob).drain()

        XCTAssertEqual(result, DrainResult(newTexts: [], completed: true, storedUnannounced: true))
    }

    /// Poison of an unknown type is recorded and acked; what it was is unknown, so nothing announces it.
    func testAPoisonEnvelopeIsStoredUnannounced() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let poison = IncomingEnvelope(
            guid: "g-poison",
            type: "no-such-type",
            sourceAci: pair.alice.aci,
            sourceDeviceId: pair.alice.deviceId,
            timestamp: 1,
            content: Data([1])
        )
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page([poison], more: false))
        accept([poison], on: bob)

        let result = try await DeliveryFixture.coordinator(bob).drain()

        XCTAssertTrue(result.storedUnannounced)
        XCTAssertTrue(try bob.messages.isProcessed(guid: "g-poison"))
    }

    /// The exhaustive classification: only a duplicate, a receipt, a typing indicator and (MSGR-19.5-IOS) a reaction
    /// are announce-free; a stored text or attachment is announced by `onNewText`, an owed reaction by its own
    /// notification, everything else must keep the relay's alert.
    func testOnlyDuplicatesReceiptsTypingAndReactionsAreAnnounceFree() {
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(EnvelopeOutcome.duplicate))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.storedText(messageID: "m", deliveryReceipt: .sent)))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.storedAttachment(messageID: "m", deliveryReceipt: .held)))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.applied(.duplicate)))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.applied(.receiptApplied(updated: 1))))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.applied(.typingApplied)))
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.applied(.reactionApplied(messageID: "m"))))
        let owed = ReactionNotice(messageID: "m", reactorAci: "a", reactedAt: 1)
        XCTAssertFalse(DeliveryCoordinator.isUnannounced(.applied(.reactionApplied(messageID: "m", notice: owed))))
        XCTAssertTrue(DeliveryCoordinator.isUnannounced(.droppedFromBlocked))
        let unannounced: [IncomingApplyOutcome] = [
            .storedUndecryptable(messageID: "m"), .storedUnsupported(messageID: "m"),
            .editApplied(messageID: "m"), .pinApplied(messageID: "m"),
            .storedDroppedContent(messageID: "m"), .timerApplied(messageID: "m", conversationID: "c"),
            .ignored, .storedText(messageID: "m", conversationID: "c"),
        ]
        for outcome in unannounced {
            XCTAssertTrue(DeliveryCoordinator.isUnannounced(.applied(outcome)), "\(outcome)")
        }
    }
}
