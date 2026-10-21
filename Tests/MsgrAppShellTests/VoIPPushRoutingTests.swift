import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-8.5-IOS AC2 / AC4 / AC5 through the REAL delegate-to-pull signal: the PushKit delegate's one call
/// (`CallKitBridge.receiveVoIPPush`, what `VoIPPushCoordinator` invokes) reports the placeholder, then runs the
/// production pull — `DeliveryModel.handlePush` → `GET /messages` on Bob's stub → `EnvelopeProcessor` decrypting
/// Alice's real Signal-encrypted `call` offer → the ONE `CallCoordinator` — and the recorded system call UI shows the
/// reconcile. Nothing here calls the coordinator directly; the offer's age comes off a pinned clock.
@MainActor
final class VoIPPushRoutingTests: XCTestCase {
    func testAPushReportsFirstThenPullsTheEncryptedOfferAndRingsOneLocallyNamedCall() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (callId, envelope) = try await fixture.sealedOffer(age: 2)
        try fixture.serve([envelope])
        let pulled = expectation(description: "the pull reached GET /messages")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { pulled.fulfill() }

        let placeholder = fixture.bridge.receiveVoIPPush()
        await fulfillment(of: [pulled], timeout: 5)
        XCTAssertEqual(
            fixture.system.reports,
            [.incoming(placeholder, CallKitFixture.placeholder)],
            "the push was not reported before its pull finished"
        )
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        await fixture.bridge.settle()

        // One call, named from local data only: the conversation has no title, so "Unknown" — never the push, an aci.
        XCTAssertEqual(fixture.system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .update(placeholder, CallSystemUpdate(displayName: "Unknown", hasVideo: false)),
        ])
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.callId, callId)
        XCTAssertEqual(session?.direction, .incoming)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1, "never acked")

        // The same push again, and the same offer redelivered: no other call.
        let again = fixture.bridge.receiveVoIPPush()
        await fixture.bridge.settle()
        XCTAssertEqual(again, placeholder)
        XCTAssertEqual(Set(fixture.system.incomingUUIDs), [placeholder], "a duplicate delivery created another call")
        XCTAssertTrue(fixture.system.endings.isEmpty)
        let still = await fixture.coordinator.activeSession
        XCTAssertEqual(still?.callId, callId)
    }

    /// AC4: the fetched offer is 61 s old — the placeholder is ended, nothing rings, exactly one missed event.
    func testAFetchedOfferSixtyOneSecondsOldEndsThePlaceholderWithOneMissedCall() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let collected = await CallEventCollector.start(fixture.coordinator)
        let (callId, envelope) = try await fixture.sealedOffer(age: 61)
        try fixture.serve([envelope])

        let placeholder = fixture.bridge.receiveVoIPPush()
        await fixture.bridge.settle()

        XCTAssertEqual(fixture.system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .ended(placeholder, .unanswered),
        ])
        let session = await fixture.coordinator.activeSession
        XCTAssertNil(session, "a stale incoming call is still up")
        try await waitForCallKit("the missed event") { collected.missed(callId) >= 1 }
        let missed = await fixture.coordinator.missedCallIds()
        XCTAssertEqual(missed, [callId])
        XCTAssertEqual(collected.missed(callId), 1)
    }

    /// The 60 s sibling rings: the boundary is the pinned clock, not whether an offer arrived.
    func testAFetchedOfferSixtySecondsOldStillRings() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let (callId, envelope) = try await fixture.sealedOffer(age: 60)
        try fixture.serve([envelope])

        let placeholder = fixture.bridge.receiveVoIPPush()
        await fixture.bridge.settle()

        XCTAssertEqual(fixture.system.reports.last, .update(placeholder, CallSystemUpdate(
            displayName: "Unknown",
            hasVideo: false
        )))
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.callId, callId)
    }

    /// The download boundary: the pull itself fails — the placeholder ends as failed; no missed call, no row.
    func testAFailedPullEndsThePlaceholderAsFailed() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        fixture.bob.server.on(VoIPPushFixture.getMessages, RouteResponse(status: 503))

        let placeholder = fixture.bridge.receiveVoIPPush()
        await fixture.bridge.settle()

        XCTAssertEqual(fixture.system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .ended(placeholder, .failed),
        ])
        let missed = await fixture.coordinator.missedCallIds()
        XCTAssertTrue(missed.isEmpty)
        XCTAssertEqual(try fixture.undecryptableRows(), 0)
    }

    /// The decrypt boundary: the offer arrives but does not decrypt — it is the usual Undecryptable row (and acked),
    /// nothing rings, and the placeholder ends.
    func testAnUndecryptableOfferEndsThePlaceholderAndLeavesTheUndecryptableRow() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let garbled = IncomingEnvelope(
            guid: UUID().uuidString.lowercased(),
            type: "ciphertext",
            sourceAci: fixture.aliceAci,
            sourceDeviceId: 1,
            timestamp: fixture.clock.milliseconds - 1000,
            content: Data(repeating: 7, count: 64)
        )
        try fixture.serve([garbled])

        let placeholder = fixture.bridge.receiveVoIPPush()
        await fixture.bridge.settle()

        XCTAssertEqual(fixture.system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .ended(placeholder, .failed),
        ])
        XCTAssertEqual(try fixture.undecryptableRows(), 1)
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(garbled.guid)").count, 1)
        let session = await fixture.coordinator.activeSession
        XCTAssertNil(session)
    }
}
