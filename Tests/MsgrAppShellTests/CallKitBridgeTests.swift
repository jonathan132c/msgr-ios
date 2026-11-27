import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-8.5-IOS AC2 / AC4 / AC6 on the bridge: a content-free VoIP push is reported BEFORE it is pulled, its offer is
/// reconciled to one call, repeats create no other call, a stale or failed pull ends the placeholder (the stale one
/// with exactly the coordinator's one `.missed`), and an offer that arrives without a push is reported only if it
/// rings. The production coordinator runs over recording signaling and a pinned clock; the pull is scripted here —
/// VoIPPushRoutingTests drives the real pull path.
@MainActor
final class CallKitBridgeTests: XCTestCase {
    private let clock = TestClock()
    private let signaling = RecordingCallSignaling()
    private let peers = InertCallPeers()
    private let system = RecordingCallSystem()
    private let uuids = SequentialUUIDs()

    private func makeBridge(
        coordinator: CallCoordinator,
        pull: @escaping @MainActor () async throws -> Void
    ) async -> CallKitBridge {
        let bridge = CallKitBridge(
            coordinator: coordinator,
            reporter: system,
            describePeer: { _ in CallPresentation.Peer(name: CallKitFixture.peerName, tintIndex: 0) },
            pull: pull,
            makeUUID: { [uuids] in uuids.make() }
        )
        await bridge.start()
        return bridge
    }

    private func coordinator() -> CallCoordinator {
        CallKitFixture.coordinator(signaling: signaling, peers: peers, clock: clock)
    }

    func testAPushIsReportedBeforeItsPullAndItsOfferBecomesThatOneNamedCall() async throws {
        let calls = coordinator()
        let callId = CallKitFixture.newCallId()
        var reportsAtPull: [RecordingCallSystem.Report]?
        let offer = try CallKitFixture.offer(callId: callId, age: 1, clock: clock)
        let bridge = await makeBridge(coordinator: calls) { [system] in
            reportsAtPull = system.reports
            await calls.receive(offer)
        }

        let reported = bridge.receiveVoIPPush()
        XCTAssertEqual(system.reports, [.incoming(reported, CallKitFixture.placeholder)], "not reported at once")
        await bridge.settle()

        XCTAssertEqual(reportsAtPull, [.incoming(reported, CallKitFixture.placeholder)], "pulled before reporting")
        XCTAssertEqual(system.reports, [
            .incoming(reported, CallKitFixture.placeholder),
            .update(reported, CallKitFixture.named),
        ])
        try await waitForCallKit("the .incoming event") { bridge.eventsHandled >= 1 }
        XCTAssertEqual(system.incomingUUIDs, [reported], "the offer was reported as a second call")
        XCTAssertTrue(system.endings.isEmpty)
    }

    func testARepeatedPushReportsTheSameCallAgainAndCreatesNoOther() async throws {
        let calls = coordinator()
        let gate = CallTestGate()
        let offer = try CallKitFixture.offer(callId: CallKitFixture.newCallId(), age: 1, clock: clock)
        var pulls = 0
        let bridge = await makeBridge(coordinator: calls) {
            pulls += 1
            await gate.wait()
            await calls.receive(offer)
        }

        let first = bridge.receiveVoIPPush()
        let whilePulling = bridge.receiveVoIPPush()
        gate.release()
        await bridge.settle()
        let afterReconcile = bridge.receiveVoIPPush()
        await bridge.settle()

        XCTAssertEqual(whilePulling, first)
        XCTAssertEqual(afterReconcile, first)
        XCTAssertEqual(Set(system.incomingUUIDs), [first], "a repeated push created another call")
        XCTAssertEqual(system.incomingUUIDs.count, 3, "every push must still be reported (PushKit)")
        XCTAssertTrue(system.endings.isEmpty, "the ringing call was ended by a repeated push")
        XCTAssertEqual(pulls, 2, "one pull per push outside an unfinished one")
        let active = await calls.activeSession
        XCTAssertEqual(active?.callId, offer.content.callId)
    }

    /// AC4: the fetched offer is 61 s old — the placeholder ends unanswered, nothing stays reported, and the
    /// coordinator's ONE `.missed` is the only one, even when the push and the offer are delivered again.
    func testAStaleFetchedOfferEndsThePlaceholderWithExactlyOneMissed() async throws {
        let calls = coordinator()
        let collected = await CallEventCollector.start(calls)
        let callId = CallKitFixture.newCallId()
        let offer = try CallKitFixture.offer(callId: callId, age: 61, clock: clock)
        let bridge = await makeBridge(coordinator: calls) { await calls.receive(offer) }

        let placeholder = bridge.receiveVoIPPush()
        await bridge.settle()
        XCTAssertEqual(system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .ended(placeholder, .unanswered),
        ], "the stale placeholder stayed up, or a stale call rang")

        // The push and the offer again: the redelivery's own placeholder ends too, and no second missed appears.
        let again = bridge.receiveVoIPPush()
        await bridge.settle()
        XCTAssertNotEqual(again, placeholder)
        XCTAssertEqual(system.reports.last, .ended(again, .failed), "the redelivery's placeholder stayed up")
        let session = await calls.activeSession
        XCTAssertNil(session, "a stale offer rang")
        XCTAssertEqual(peers.connections, 0, "a stale offer started media")

        // A later fresh offer is a barrier: once the collector saw it, it saw every earlier event.
        let barrier = CallKitFixture.newCallId()
        try await calls.receive(CallKitFixture.offer(callId: barrier, age: 0, clock: clock))
        try await waitForCallKit("the barrier offer") {
            collected.events.contains(.incoming(CallSession(
                callId: barrier,
                peerAci: CallKitFixture.peer,
                direction: .incoming,
                video: false
            )))
        }
        XCTAssertEqual(collected.missed(callId), 1, "exactly one missed event for the stale call")
    }

    /// The 60 s sibling still rings: the stale gate is measured off the pinned clock, not the offer's presence.
    func testAnOfferExactlySixtySecondsOldStillRings() async throws {
        let calls = coordinator()
        let offer = try CallKitFixture.offer(callId: CallKitFixture.newCallId(), age: 60, clock: clock)
        let bridge = await makeBridge(coordinator: calls) { await calls.receive(offer) }

        let placeholder = bridge.receiveVoIPPush()
        await bridge.settle()

        XCTAssertEqual(system.reports.last, .update(placeholder, CallKitFixture.named))
        XCTAssertTrue(system.endings.isEmpty)
    }

    func testAFailedPullEndsThePlaceholderAsFailedWithoutAMissedCall() async {
        let calls = coordinator()
        let bridge = await makeBridge(coordinator: calls) { throw DeliveryFailure.network }

        let placeholder = bridge.receiveVoIPPush()
        await bridge.settle()

        XCTAssertEqual(system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .ended(placeholder, .failed),
        ])
        let missed = await calls.missedCallIds()
        XCTAssertTrue(missed.isEmpty)
    }

    /// AC6 with its positive control: a 61 s socket offer (already decrypted, no push) is never reported, while a
    /// fresh socket offer is reported exactly once — so the silence is the stale rule, not a bridge that never listens.
    func testAStaleSocketOfferIsNeverReportedButAFreshOneIsReportedOnce() async throws {
        let calls = coordinator()
        let bridge = await makeBridge(coordinator: calls) { XCTFail("a socket offer pulled") }

        try await calls.receive(CallKitFixture.offer(callId: CallKitFixture.newCallId(), age: 61, clock: clock))
        try await waitForCallKit("the .missed event") { bridge.eventsHandled >= 1 }
        XCTAssertEqual(system.reports, [], "an already-stale offer reached CallKit")

        let fresh = CallKitFixture.newCallId()
        try await calls.receive(CallKitFixture.offer(callId: fresh, age: 0, clock: clock))
        try await waitForCallKit("the fresh offer's report") { !system.reports.isEmpty }
        XCTAssertEqual(system.reports, [.incoming(SequentialUUIDs.uuid(1), CallKitFixture.named)])
    }

    func testAPlaceholderAnsweredBeforeItsOfferArrivedAcceptsThatCall() async throws {
        let calls = coordinator()
        let gate = CallTestGate()
        let offer = try CallKitFixture.offer(callId: CallKitFixture.newCallId(), age: 1, clock: clock)
        let bridge = await makeBridge(coordinator: calls) {
            await gate.wait()
            await calls.receive(offer)
        }

        let placeholder = bridge.receiveVoIPPush()
        XCTAssertTrue(bridge.perform(.answer(placeholder)))
        gate.release()
        await bridge.settle()

        XCTAssertEqual(signaling.sent, [.answer], "the early Accept was lost")
        let phase = await calls.activePhase
        XCTAssertEqual(phase, .connecting)
    }

    /// MSGR-8.12-IOS: a lock-screen answer of a placeholder configures the session before the system activates it —
    /// before its offer was even pulled — and the later reconcile accepts that call without switching audio again.
    func testAPlaceholderAnswerPreparesCallAudioBeforeItsOfferArrived() async throws {
        let calls = coordinator()
        let gate = CallTestGate()
        let audio = RecordingCallAudio()
        let offer = try CallKitFixture.offer(callId: CallKitFixture.newCallId(), age: 1, clock: clock)
        let bridge = CallKitBridge(
            coordinator: calls,
            reporter: system,
            describePeer: { _ in CallPresentation.Peer(name: CallKitFixture.peerName, tintIndex: 0) },
            pull: {
                await gate.wait()
                await calls.receive(offer)
            },
            audio: { audio },
            makeUUID: { [uuids] in uuids.make() }
        )
        await bridge.start()

        let placeholder = bridge.receiveVoIPPush()
        XCTAssertTrue(bridge.perform(.answer(placeholder)))
        XCTAssertEqual(audio.steps, [.systemOwned, .prepared(video: false)], "answered before the session was set up")
        bridge.systemAudioActivated()
        gate.release()
        await bridge.settle()

        XCTAssertEqual(signaling.sent, [.answer], "the early Accept was lost")
        XCTAssertEqual(audio.steps, [.systemOwned, .prepared(video: false), .activated])
    }

    func testAPlaceholderDeclinedBeforeItsOfferArrivedDeclinesThatCallWithoutRinging() async throws {
        let calls = coordinator()
        let gate = CallTestGate()
        let offer = try CallKitFixture.offer(callId: CallKitFixture.newCallId(), age: 1, clock: clock)
        let bridge = await makeBridge(coordinator: calls) {
            await gate.wait()
            await calls.receive(offer)
        }

        let placeholder = bridge.receiveVoIPPush()
        XCTAssertTrue(bridge.perform(.end(placeholder)))
        gate.release()
        await bridge.settle()

        XCTAssertEqual(signaling.sent, [.hangup], "the peer was not told")
        XCTAssertEqual(system.reports, [.incoming(placeholder, CallKitFixture.placeholder)], "a declined call rang")
        let session = await calls.activeSession
        XCTAssertNil(session)
    }
}
