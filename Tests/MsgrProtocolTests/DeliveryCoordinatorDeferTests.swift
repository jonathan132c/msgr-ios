import Foundation
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-4.21-IOS: an envelope `deferEnvelope` leaves to another process (the extension leaves calls and own-device
/// syncs to the app) is SKIPPED — unprocessed, unacked — and the drain goes on with the envelopes after it, so a
/// deferred envelope at the head of the mailbox never starves every later drain.
final class DeliveryCoordinatorDeferTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func coordinator(
        _ bob: MessagingParty,
        deferring deferred: Set<String>,
        afterDrain: @escaping @Sendable () async -> Void = {}
    ) -> DeliveryCoordinator {
        DeliveryCoordinator(
            processor: bob.processor,
            messages: bob.messages,
            client: bob.server.client,
            afterDrain: afterDrain,
            deferEnvelope: { deferred.contains($0.guid) }
        )
    }

    func testADeferredEnvelopeIsSkippedAndTheLaterOnesAreStillProcessed() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["left for the app", "for the extension"])
        XCTAssertLessThan(sent[0].timestamp, sent[1].timestamp, "the deferred envelope is the oldest")
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: false))
        for envelope in sent {
            bob.server.on(DeliveryFixture.delete(envelope.guid), ProtocolFixture.accepted)
        }
        let drains = Locked(0)
        let coordinator = coordinator(bob, deferring: [sent[0].guid], afterDrain: { drains.mutate { $0 += 1 } })

        let result = try await coordinator.drain()

        XCTAssertEqual(result.newTexts.count, 1, "the envelope after the deferred one was stored")
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [sent[1].guid], "only the processed envelope is acked")
        XCTAssertFalse(try bob.messages.isProcessed(guid: sent[0].guid), "the deferred envelope stays for the app")
        XCTAssertTrue(try bob.messages.isProcessed(guid: sent[1].guid))
        XCTAssertEqual(drains.value, 0, "a drain that left an envelope behind skips afterDrain")
    }

    /// The relay re-serves a skipped envelope on every GET (it has no cursor): a page holding nothing but deferred
    /// envelopes ends the drain after one fetch even when it says `more`, instead of fetching it forever.
    func testAPageOfOnlyDeferredEnvelopesEndsTheDrainAfterOneFetch() async throws {
        let pair = try await DeliveryFixture.pair(in: XCTUnwrap(directory))
        let bob = pair.bob
        let sent = try await DeliveryFixture.envelopes(pair, ["one", "two"])
        try bob.server.on(DeliveryFixture.getMessages, DeliveryFixture.page(sent, more: true))
        let coordinator = coordinator(bob, deferring: Set(sent.map(\.guid)))

        let result = try await coordinator.drain()

        XCTAssertEqual(result.newTexts, [])
        XCTAssertEqual(bob.server.requests(DeliveryFixture.getMessages).count, 1, "no refetch of the same page")
        XCTAssertEqual(DeliveryFixture.deletedGuids(bob), [])
    }
}
