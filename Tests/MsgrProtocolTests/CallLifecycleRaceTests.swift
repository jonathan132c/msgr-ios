import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// Suspend the real coordinator at media boundaries; ending a call must prevent later negotiation.
final class CallLifecycleRaceTests: XCTestCase {
    func testHangupDuringOfferCreationDoesNotSendAnOfferOrReportSuccess() async {
        let rig = CallRaceRig(stage: .offer)
        let start = Task { try await rig.calls.startVoiceCall(peerAci: CallRaceRig.peer) }
        await fulfillment(of: [rig.gate.entered], timeout: 3)
        let session = await rig.calls.activeSession
        await rig.calls.hangup(callId: session?.callId ?? "missing")
        rig.gate.release()
        let result = await start.result
        if case let .success(started) = result {
            XCTFail("an ended call reported a successful start")
            await rig.calls.hangup(callId: started.callId)
        }
        XCTAssertNotNil(session)
        XCTAssertFalse(rig.signaling.sent.contains(.offer))
        XCTAssertEqual(rig.media.connection.calls.last, .close)
    }

    func testShutdownDuringConfigurationRetiresTheCoordinatorPermanently() async throws {
        let rig = CallRaceRig(stage: .configuration)
        let start = Task { try await rig.calls.startVoiceCall(peerAci: CallRaceRig.peer) }
        await fulfillment(of: [rig.gate.entered], timeout: 3)
        await rig.calls.shutdown()
        rig.gate.release()
        let result = await start.result
        if case .success = result {
            XCTFail("shutdown let a suspended start complete")
        }
        try await rig.calls.receive(rig.incoming())
        do {
            try await rig.calls.startVoiceCall(peerAci: CallRaceRig.peer)
            XCTFail("a retired coordinator accepted a new call")
        } catch { XCTAssertEqual(error, .notAllowed) }
        XCTAssertEqual(rig.media.createdCount, 0)
        XCTAssertFalse(rig.signaling.sent.contains(.offer))
        let active = await rig.calls.activeSession
        XCTAssertNil(active)
        XCTAssertEqual(rig.signaling.sent, [], "account teardown must not wait on a hangup request")
        let finished = expectation(description: "a late subscription terminates")
        let events = await rig.calls.events()
        let subscriber = Task {
            var iterator = events.makeAsyncIterator()
            let next = await iterator.next()
            XCTAssertNil(next)
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 3)
        subscriber.cancel()
        await subscriber.value
    }

    func testHangupDuringIncomingNegotiationDoesNotCreateOrSendALaterAnswer() async throws {
        for stage in [CallRaceStage.remoteDescription, .answer] {
            let rig = CallRaceRig(stage: stage)
            let signal = try rig.incoming()
            await rig.calls.receive(signal)
            let accept = Task { await rig.calls.accept(callId: signal.content.callId) }
            await fulfillment(of: [rig.gate.entered], timeout: 3)
            await rig.calls.hangup(callId: signal.content.callId)
            rig.gate.release()
            await accept.value
            XCTAssertFalse(rig.signaling.sent.contains(.answer), "answer after ending at \(stage)")
            if stage == .remoteDescription {
                XCTAssertFalse(rig.media.connection.calls.contains(.createAnswer))
            }
        }
    }

    func testHangupDuringConfigurationOrFactoryLeavesNoActiveMedia() async {
        for stage in [CallRaceStage.configuration, .factory] {
            let rig = CallRaceRig(stage: stage)
            let start = Task { try await rig.calls.startVoiceCall(peerAci: CallRaceRig.peer) }
            await fulfillment(of: [rig.gate.entered], timeout: 3)
            let session = await rig.calls.activeSession
            await rig.calls.hangup(callId: session?.callId ?? "missing")
            rig.gate.release()
            let result = await start.result
            if case let .success(started) = result {
                XCTFail("an ended call started after \(stage)")
                await rig.calls.hangup(callId: started.callId)
            }
            let active = await rig.calls.activeSession
            XCTAssertNotNil(session)
            XCTAssertNil(active)
            XCTAssertFalse(rig.signaling.sent.contains(.offer))
            if stage == .configuration {
                XCTAssertEqual(rig.media.createdCount, 0)
            } else {
                XCTAssertEqual(rig.media.connection.calls.last, .close)
            }
        }
    }

    func testMuteWhileConfigurationOrFactoryWaitsAppliesBeforeNegotiation() async {
        for stage in [CallRaceStage.configuration, .factory] {
            let rig = CallRaceRig(stage: stage)
            let start = Task { try await rig.calls.startVoiceCall(peerAci: CallRaceRig.peer) }
            await fulfillment(of: [rig.gate.entered], timeout: 3)
            let session = await rig.calls.activeSession
            await rig.calls.setMuted(true, callId: session?.callId ?? "missing")
            rig.gate.release()
            let result = await start.result
            guard case let .success(started) = result else {
                XCTFail("muted call could not start: \(result)")
                continue
            }
            XCTAssertNotNil(session)
            XCTAssertFalse(rig.media.connection.audioEnabledAtOffer, "mute lost across \(stage)")
            XCTAssertEqual(rig.media.connection.calls.first, .setAudioEnabled(false))
            await rig.calls.hangup(callId: started.callId)
        }
    }
}

private enum CallRaceStage: Sendable {
    case configuration, factory, offer, remoteDescription, answer
}

/// Release is idempotent and remembered, so cleanup also covers a late arrival after a timed-out expectation.
private final class CallRaceGate: @unchecked Sendable {
    let entered = XCTestExpectation(description: "the named media boundary was entered")
    private let lock = NSLock()
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                if released {
                    return true
                }
                self.continuation = continuation
                return false
            }
            entered.fulfill()
            if resume {
                continuation.resume()
            }
        }
    }

    func release() {
        let waiting = lock.withLock {
            released = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

private struct CallRaceRig {
    static let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
    let gate: CallRaceGate
    let signaling: CallRaceSignaling
    let media: CallRaceFactory
    let calls: CallCoordinator

    init(stage: CallRaceStage) {
        let gate = CallRaceGate()
        let signaling = CallRaceSignaling()
        let media = CallRaceFactory(stage: stage, gate: gate)
        self.gate = gate
        self.signaling = signaling
        self.media = media
        calls = CallCoordinator(signaling: signaling, peers: media, configuration: { video in
            if stage == .configuration {
                await gate.pause()
            }
            return PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
        }, camera: ScriptedCamera(true))
    }

    func incoming() throws -> IncomingCallSignal {
        try IncomingCallSignal(
            sourceAci: Self.peer, sourceDeviceId: 1,
            serverTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
            content: XCTUnwrap(CallContent(callId: UUID().uuidString, type: .offer, sdp: CallFixture.offerSDP))
        )
    }
}

private final class CallRaceSignaling: CallSignaling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CallContent.SignalType] = []
    var sent: [CallContent.SignalType] {
        lock.withLock { recorded }
    }

    func sendCall(_ call: CallContent, to _: String) async throws(MessageSendFailure) {
        lock.withLock { recorded.append(call.type) }
    }

    func allowsCall(with _: String) async -> Bool {
        true
    }
}

private final class CallRaceFactory: PeerConnectionFactory, @unchecked Sendable {
    let connection: CallRacePeer
    private let stage: CallRaceStage
    private let gate: CallRaceGate
    private let lock = NSLock()
    private var created = 0
    var createdCount: Int {
        lock.withLock { created }
    }

    init(stage: CallRaceStage, gate: CallRaceGate) {
        self.stage = stage
        self.gate = gate
        connection = CallRacePeer(stage: stage, gate: gate)
    }

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration, events _: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        lock.withLock { created += 1 }
        if stage == .factory {
            await gate.pause()
        }
        return connection
    }
}

private final class CallRacePeer: PeerConnecting, @unchecked Sendable {
    private let stage: CallRaceStage
    private let gate: CallRaceGate
    private let lock = NSLock()
    private var recorded: [FakePeerConnection.Call] = []
    private var enabled = true
    private var enabledAtOffer = true
    var calls: [FakePeerConnection.Call] {
        lock.withLock { recorded }
    }

    var audioEnabledAtOffer: Bool {
        lock.withLock { enabledAtOffer }
    }

    init(stage: CallRaceStage, gate: CallRaceGate) {
        self.stage = stage
        self.gate = gate
    }

    func createOffer() async throws -> String {
        lock.withLock {
            recorded.append(.createOffer)
            enabledAtOffer = enabled
        }
        if stage == .offer {
            await gate.pause()
        }
        return CallFixture.offerSDP
    }

    func createAnswer() async throws -> String {
        lock.withLock { recorded.append(.createAnswer) }
        if stage == .answer {
            await gate.pause()
        }
        return CallFixture.answerSDP
    }

    func setRemoteDescription(_ sdp: String, isOffer: Bool) async throws {
        lock.withLock { recorded.append(.setRemoteDescription(sdp, isOffer: isOffer)) }
        if stage == .remoteDescription {
            await gate.pause()
        }
    }

    func addCandidate(_ candidate: CallContent.Candidate) async throws {
        lock.withLock { recorded.append(.addCandidate(candidate)) }
    }

    func setAudioEnabled(_ enabled: Bool) async {
        lock.withLock {
            self.enabled = enabled
            recorded.append(.setAudioEnabled(enabled))
        }
    }

    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        lock.withLock { recorded.append(.setVideoEnabled(enabled)) }
        return enabled
    }

    func setCameraFacing(_ facing: CameraFacing) async {
        lock.withLock { recorded.append(.setCameraFacing(facing)) }
    }

    func close() async {
        lock.withLock { recorded.append(.close) }
    }
}
