import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-8.5-IOS AC3: CallKit's start / answer / end / mute / reset callbacks act only on the callId their UUID maps
/// to (an unknown UUID never reaches the coordinator), call audio runs only between `didActivate` and
/// `didDeactivate` / the end, the explicit End (the peer is told) is kept apart from a timed-out call (nothing sent),
/// and the call screen's Accept / End go through the system. The production coordinator over recording signaling.
@MainActor
final class CallKitActionTests: XCTestCase {
    private let clock = TestClock()
    private let signaling = RecordingCallSignaling()
    private let peers = InertCallPeers()
    private let system = RecordingCallSystem()
    private let audio = RecordingCallAudio()
    private let uuids = SequentialUUIDs()
    private let unknown = SequentialUUIDs.uuid(99)

    private func makeBridge(
        ringback: any CallRingbackPlaying = UnavailableCallRingback()
    ) async -> (CallCoordinator, CallKitBridge) {
        let calls = CallKitFixture.coordinator(signaling: signaling, peers: peers, clock: clock, ringback: ringback)
        let audio = audio
        let bridge = CallKitBridge(
            coordinator: calls,
            reporter: system,
            describePeer: { _ in CallPresentation.Peer(name: CallKitFixture.peerName, tintIndex: 0) },
            pull: {},
            audio: { audio },
            makeUUID: { [uuids] in uuids.make() }
        )
        await bridge.start()
        return (calls, bridge)
    }

    /// A fresh offer rings through the socket path; returns its callId and the UUID CallKit was given.
    private func ringing(_ calls: CallCoordinator) async throws -> (callId: String, uuid: UUID) {
        let callId = CallKitFixture.newCallId()
        let before = system.incomingUUIDs.count
        try await calls.receive(CallKitFixture.offer(callId: callId, age: 0, clock: clock))
        try await waitForCallKit("the ringing call's report") { system.incomingUUIDs.count > before }
        return try (callId, XCTUnwrap(system.incomingUUIDs.last))
    }

    func testAnUnknownUUIDNeverReachesTheCoordinatorAndTheMatchingOneDrivesOnlyItsCall() async throws {
        let (calls, bridge) = await makeBridge()
        let (callId, uuid) = try await ringing(calls)

        XCTAssertFalse(bridge.perform(.answer(unknown)))
        XCTAssertFalse(bridge.perform(.setMuted(unknown, true)))
        XCTAssertFalse(bridge.perform(.end(unknown)))
        XCTAssertFalse(bridge.perform(.start(unknown)))
        await bridge.settle()
        XCTAssertEqual(signaling.sent, [], "an unknown UUID reached the coordinator")
        let ringingPhase = await calls.activePhase
        XCTAssertEqual(ringingPhase, .incomingRinging)
        XCTAssertEqual(peers.connections, 0)

        XCTAssertTrue(bridge.perform(.answer(uuid)))
        await bridge.settle()
        XCTAssertEqual(signaling.sent, [.answer])
        let session = await calls.activeSession
        XCTAssertEqual(session?.callId, callId)

        XCTAssertTrue(bridge.perform(.setMuted(uuid, true)))
        await bridge.settle()
        XCTAssertEqual(peers.audioEnabled.last, false, "CallKit's mute did not reach the call's media")
    }

    func testCallAudioRunsOnlyBetweenDidActivateAndDeactivationOrTheEnd() async throws {
        let (calls, bridge) = await makeBridge()
        let (_, uuid) = try await ringing(calls)
        XCTAssertEqual(audio.steps, [.systemOwned], "CallKit must own the session before the call can start")

        XCTAssertTrue(bridge.perform(.answer(uuid)))
        await bridge.settle()
        XCTAssertEqual(audio.audioSteps, [], "call audio started before didActivate")

        bridge.systemAudioActivated()
        bridge.systemAudioDeactivated()
        XCTAssertEqual(audio.audioSteps, [.activated, .deactivated])

        bridge.systemAudioActivated()
        XCTAssertTrue(bridge.perform(.end(uuid)))
        await bridge.settle()
        XCTAssertEqual(audio.audioSteps, [.activated, .deactivated, .activated, .stopped], "End left audio running")
    }

    /// MSGR-8.12-IOS: the answer configures the session synchronously, before CallKit fulfils it and activates the
    /// session, and before the accept builds the peer connection — the order an outgoing call has; an unknown UUID
    /// prepares nothing.
    func testAnAnswerPreparesCallAudioBeforeTheSystemActivatesIt() async throws {
        let (calls, bridge) = await makeBridge()
        let (_, uuid) = try await ringing(calls)
        XCTAssertFalse(bridge.perform(.answer(unknown)))
        XCTAssertEqual(audio.steps, [.systemOwned])

        XCTAssertTrue(bridge.perform(.answer(uuid)))
        XCTAssertEqual(audio.steps, [.systemOwned, .prepared(video: false)], "answered before the session was set up")
        XCTAssertEqual(signaling.sent, [], "the accept ran before the answer returned")
        bridge.systemAudioActivated()
        await bridge.settle()
        XCTAssertEqual(signaling.sent, [.answer])
        XCTAssertEqual(audio.steps, [.systemOwned, .prepared(video: false), .activated])
    }

    func testCallKitEndStopsConfirmedOutgoingRingback() async throws {
        let player = RecordingCallRingback()
        let (calls, bridge) = await makeBridge(ringback: player)
        let session = try await calls.startVoiceCall(peerAci: CallKitFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        try await waitForCallKit("outgoing system start transaction") { !self.system.reports.isEmpty }
        XCTAssertEqual(player.live, [session.callId])
        let reports = system.reports
        bridge.handle(.ringback(callId: session.callId, true))
        bridge.handle(.ringback(callId: session.callId, false))
        XCTAssertEqual(system.reports, reports, "playback notifications changed system call reporting")
        XCTAssertTrue(bridge.perform(.end(SequentialUUIDs.uuid(1))))
        await bridge.settle()
        XCTAssertTrue(player.live.isEmpty)
        let active = await calls.activeSession
        XCTAssertNil(active)
        await calls.shutdown()
    }

    func testProviderResetStopsConfirmedOutgoingRingback() async throws {
        let player = RecordingCallRingback()
        let (calls, bridge) = await makeBridge(ringback: player)
        let session = try await calls.startVideoCall(peerAci: CallKitFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        try await waitForCallKit("outgoing video system call") { !self.system.reports.isEmpty }
        XCTAssertEqual(player.live, [session.callId])
        bridge.providerDidReset()
        await bridge.settle()
        XCTAssertTrue(player.live.isEmpty)
        await calls.shutdown()
    }

    func testReceivedTimeoutStopsOutgoingRingbackAndReportsUnanswered() async throws {
        let player = RecordingCallRingback()
        let (calls, bridge) = await makeBridge(ringback: player)
        let session = try await calls.startVoiceCall(peerAci: CallKitFixture.peer)
        await fulfillment(of: [player.started], timeout: 5)
        try await waitForCallKit("outgoing call reported to CallKit") { !self.system.reports.isEmpty }
        XCTAssertEqual(player.live, [session.callId])
        try await calls.receive(CallKitFixture.step(.hangup, callId: session.callId, reason: "timeout", clock: clock))
        try await waitForCallKit("remote-timeout system cleanup") { !self.system.endings.isEmpty }
        XCTAssertEqual(system.endings, [.ended(SequentialUUIDs.uuid(1), .unanswered)])
        XCTAssertTrue(player.live.isEmpty)
        await bridge.settle()
        await calls.shutdown()
    }

    func testAPeerHangupEndsTheSystemCallAndStopsAudio() async throws {
        let (calls, bridge) = await makeBridge()
        let (callId, uuid) = try await ringing(calls)
        XCTAssertTrue(bridge.perform(.answer(uuid)))
        await bridge.settle()
        bridge.systemAudioActivated()

        try await calls.receive(CallKitFixture.step(.hangup, callId: callId, clock: clock))
        try await waitForCallKit("the remote end") { !system.endings.isEmpty }

        XCTAssertEqual(system.endings, [.ended(uuid, .remoteEnded)])
        XCTAssertEqual(audio.audioSteps.last, .stopped)
    }

    /// The explicit stop (CallKit's End: the peer is told) versus a call the caller's timer ended (nothing is sent;
    /// CallKit shows it unanswered).
    func testAnExplicitEndTellsThePeerAndATimedOutCallDoesNot() async throws {
        let (calls, bridge) = await makeBridge()
        let (_, explicit) = try await ringing(calls)
        XCTAssertTrue(bridge.perform(.end(explicit)))
        await bridge.settle()
        XCTAssertEqual(signaling.sent, [.hangup], "End did not tell the peer")
        XCTAssertTrue(system.endings.isEmpty, "the system's own End was reported back to it")

        let (timedOut, uuid) = try await ringing(calls)
        try await calls.receive(CallKitFixture.step(.hangup, callId: timedOut, reason: "timeout", clock: clock))
        try await waitForCallKit("the timed-out end") { !system.endings.isEmpty }
        XCTAssertEqual(system.endings, [.ended(uuid, .unanswered)])
        XCTAssertEqual(signaling.sent, [.hangup], "a timed-out call sent something")
    }

    func testProviderResetHangsUpTheActiveCallOnceAndForgetsEveryUUID() async throws {
        let (calls, bridge) = await makeBridge()
        let (_, uuid) = try await ringing(calls)
        XCTAssertTrue(bridge.perform(.answer(uuid)))
        await bridge.settle()
        bridge.systemAudioActivated()

        bridge.providerDidReset()
        await bridge.settle()

        XCTAssertEqual(signaling.sent, [.answer, .hangup], "reset must end the call exactly once")
        XCTAssertFalse(bridge.perform(.end(uuid)), "a reset call's UUID still acts")
        XCTAssertTrue(system.endings.isEmpty, "a reset call was reported back to the system")
        XCTAssertEqual(audio.audioSteps.last, .stopped)
        let session = await calls.activeSession
        XCTAssertNil(session)
    }

    func testAnOutgoingCallIsStartedThroughTheSystemAndReportedConnected() async throws {
        let (calls, bridge) = await makeBridge()

        try await calls.startVoiceCall(peerAci: CallKitFixture.peer)
        try await waitForCallKit("the start transaction") { !system.reports.isEmpty }
        let uuid = SequentialUUIDs.uuid(1)
        XCTAssertEqual(system.reports, [.start(uuid, CallKitFixture.named)])
        XCTAssertTrue(bridge.perform(.start(uuid)))
        XCTAssertFalse(bridge.perform(.start(unknown)), "the system placed a call msgr never started")

        peers.emit(.state(.connected))
        try await waitForCallKit("the connected report") { system.reports.contains(.connected(uuid)) }
    }

    /// MSGR-8.11-IOS: CallKit activates the session it finds once the start action is fulfilled; the ringback can only
    /// play after that `didActivate`. So the call's audio session is configured (never activated) BEFORE the start
    /// transaction is even requested — not later on the peer connection's own task, which races the activation.
    func testOutgoingStartConfiguresCallAudioBeforeFulfill() async throws {
        for video in [false, true] {
            let system = RecordingCallSystem()
            let audio = RecordingCallAudio()
            system.audio = audio
            let calls = CallKitFixture.coordinator(signaling: signaling, peers: peers, clock: clock)
            let bridge = CallKitBridge(
                coordinator: calls,
                reporter: system,
                describePeer: { _ in CallPresentation.Peer(name: CallKitFixture.peerName, tintIndex: 0) },
                pull: {},
                audio: { audio },
                makeUUID: { [uuids] in uuids.make() }
            )
            await bridge.start()
            let session = video
                ? try await calls.startVideoCall(peerAci: CallKitFixture.peer)
                : try await calls.startVoiceCall(peerAci: CallKitFixture.peer)
            try await waitForCallKit("the start transaction") { !system.audioAtStart.isEmpty }

            XCTAssertEqual(
                system.audioAtStart, [[.systemOwned, .prepared(video: video)]],
                "the start transaction was requested before the call's audio session was configured"
            )
            guard case let .start(uuid, _)? = system.reports.first else {
                return XCTFail("no start transaction")
            }
            XCTAssertTrue(bridge.perform(.start(uuid)))
            XCTAssertEqual(audio.audioSteps, [], "configuring the session must not switch call audio on")
            bridge.systemAudioActivated()
            XCTAssertEqual(audio.audioSteps, [.activated])
            await calls.hangup(callId: session.callId)
            await bridge.settle()
            await calls.shutdown()
        }
    }

    func testAnInAppMuteIsMirroredOnceAndCallKitsMuteReachesTheCoordinatorOnce() async throws {
        let (calls, bridge) = await makeBridge()
        let (callId, uuid) = try await ringing(calls)
        XCTAssertTrue(bridge.perform(.answer(uuid)))
        await bridge.settle()

        await calls.setMuted(true, callId: callId)
        try await waitForCallKit("the mirrored mute") { system.reports.contains(.muted(uuid, true)) }
        XCTAssertTrue(bridge.perform(.setMuted(uuid, true)), "the system's echo of the mirrored mute")
        await bridge.settle()
        let muteCalls = peers.audioEnabled.filter { !$0 }.count
        XCTAssertEqual(muteCalls, 1, "the echo muted the media again")

        XCTAssertTrue(bridge.perform(.setMuted(uuid, false)))
        await bridge.settle()
        try await waitForCallKit("the unmute event") { bridge.eventsHandled >= 4 }
        XCTAssertEqual(system.reports.filter { $0 == .muted(uuid, false) }.count, 0, "CallKit's own unmute echoed")
        XCTAssertEqual(peers.audioEnabled.last, true)
    }

    /// The call screen's Accept and End go to CallKit (so it activates the audio session); without a system call they
    /// act on the coordinator directly.
    func testTheCallScreensAcceptAndEndAreRoutedThroughTheSystem() async throws {
        let (calls, bridge) = await makeBridge()
        let (callId, uuid) = try await ringing(calls)
        let routing = SystemCallRouting(
            answer: { bridge.requestAnswer(callId: $0) },
            end: { bridge.requestEnd(callId: $0) }
        )
        let controls = CoordinatorCallControls(coordinator: calls, callId: callId, system: routing)

        await controls.accept()
        XCTAssertEqual(system.reports.last, .answer(uuid))
        XCTAssertEqual(signaling.sent, [], "Accept bypassed CallKit")
        await controls.end()
        XCTAssertEqual(system.reports.last, .end(uuid))
        XCTAssertEqual(signaling.sent, [], "End bypassed CallKit")

        let direct = CoordinatorCallControls(
            coordinator: calls,
            callId: callId,
            system: SystemCallRouting(answer: { _ in false }, end: { _ in false })
        )
        await direct.end()
        XCTAssertEqual(signaling.sent, [.hangup], "without a system call End did nothing")
    }
}
