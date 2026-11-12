import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// Effects from independent adapters share one ordered ledger, so stop-before-SDP is an ordering assertion.
final class RingbackLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var effects: [String] {
        lock.withLock { recorded }
    }

    func append(_ effect: String) {
        lock.withLock { recorded.append(effect) }
    }
}

/// Named boundary; callers use bounded XCTest expectations and always release and join the suspended operation.
final class RingbackGate: @unchecked Sendable {
    let entered: XCTestExpectation
    private let lock = NSLock()
    private var released = false
    private var announced = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ name: String) {
        entered = XCTestExpectation(description: name)
    }

    func pause() async {
        await withCheckedContinuation { continuation in
            let (resume, announce) = lock.withLock {
                let announce = !announced
                announced = true
                guard !released else { return (true, announce) }
                waiters.append(continuation)
                return (false, announce)
            }
            if announce {
                entered.fulfill()
            }
            if resume {
                continuation.resume()
            }
        }
    }

    func release() {
        let pending = lock.withLock {
            released = true
            defer { waiters = [] }
            return waiters
        }
        pending.forEach { $0.resume() }
    }
}

/// Models actual playback; the coordinator must cancel a start still suspended at its gate before stopping it.
final class RecordingRingback: CallRingbackPlaying, @unchecked Sendable {
    let started = XCTestExpectation(description: "the fake confirms actual looping playback")
    let stopped = XCTestExpectation(description: "the fake completes playback stop")
    let attempted = XCTestExpectation(description: "the player evaluated the start request")
    let ledger: RingbackLedger
    let startGate: RingbackGate?
    let stopGate: RingbackGate?
    private let succeeds: Bool
    private let lock = NSLock()
    private var callbacks: [String: AsyncStream<Bool>.Continuation] = [:]
    private var playing: Set<String> = []
    private var requested: [(String, Bool)] = []
    private var stoppedIds: [String] = []
    private var attemptedOnce = false

    init(
        ledger: RingbackLedger = RingbackLedger(),
        succeeds: Bool = true,
        startGate: RingbackGate? = nil,
        stopGate: RingbackGate? = nil
    ) {
        self.ledger = ledger
        self.succeeds = succeeds
        self.startGate = startGate
        self.stopGate = stopGate
    }

    var live: Set<String> {
        lock.withLock { playing }
    }

    var videos: [Bool] {
        lock.withLock { requested.map(\.1) }
    }

    var stops: [String] {
        lock.withLock { stoppedIds }
    }

    func start(callId: String, video: Bool, playback: AsyncStream<Bool>.Continuation) async {
        lock.withLock { requested.append((callId, video)) }
        await startGate?.pause()
        lock.withLock {
            if !attemptedOnce {
                attemptedOnce = true
                attempted.fulfill()
            }
            guard !Task.isCancelled else {
                playback.finish()
                return
            }
            callbacks[callId] = playback
            if succeeds {
                playing.insert(callId)
                ledger.append("playing")
                started.fulfill()
            }
            playback.yield(succeeds)
        }
    }

    func stop(callId: String) async {
        await stopGate?.pause()
        lock.withLock {
            playing.remove(callId)
            stoppedIds.append(callId)
            callbacks[callId]?.yield(false)
            callbacks[callId]?.finish()
            callbacks[callId] = nil
            ledger.append("stop-completed")
            stopped.fulfill()
        }
    }
}

/// Intercepts SDP application in the same ledger as the player, and offers controlled peer events/failures.
final class RingbackPeers: PeerConnectionFactory, PeerConnecting, @unchecked Sendable {
    enum Failure: Error { case offer }
    let ledger: RingbackLedger
    let failsOffer: Bool
    private let lock = NSLock()
    private var stream: AsyncStream<PeerConnectionEvent>.Continuation?

    init(ledger: RingbackLedger, failsOffer: Bool = false) {
        self.ledger = ledger
        self.failsOffer = failsOffer
    }

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration, events: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        lock.withLock { stream = events }
        return self
    }

    func emit(_ event: PeerConnectionEvent) {
        lock.withLock { stream }?.yield(event)
    }

    func createOffer() async throws -> String {
        if failsOffer {
            throw Failure.offer
        }
        return CallFixture.offerSDP
    }

    func createAnswer() async throws -> String {
        CallFixture.answerSDP
    }

    func setRemoteDescription(_: String, isOffer _: Bool) async throws {
        ledger.append("remote-description-applied")
        emit(.state(.connected))
    }

    func addCandidate(_: CallContent.Candidate) async throws {}
    func setAudioEnabled(_: Bool) async {}
    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        enabled
    }

    func setCameraFacing(_: CameraFacing) async {}

    func close() async {
        ledger.append("peer-closed")
    }
}

enum RingbackFixture {
    static let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"

    static func coordinator(
        player: RecordingRingback,
        peers: RingbackPeers,
        camera: ScriptedCamera = ScriptedCamera(true)
    ) -> CallCoordinator {
        CallCoordinator(
            signaling: RingbackSignaling(), peers: peers,
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            }, camera: camera, ringback: player
        )
    }

    static func signal(
        _ type: CallContent.SignalType, session: CallSession, reason: String? = nil
    ) throws -> IncomingCallSignal {
        try IncomingCallSignal(
            sourceAci: peer, sourceDeviceId: 1, serverTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
            content: XCTUnwrap(CallContent(
                callId: session.callId, type: type,
                sdp: type == .answer ? CallFixture.answerSDP : nil, video: session.video, reason: reason
            ))
        )
    }

    /// Bounded on each named event; never assert on the task that merely requested the asynchronous effect.
    static func until(
        _ iterator: inout AsyncStream<CallEvent>.Iterator, _ expected: CallEvent
    ) async throws -> [CallEvent] {
        var observed: [CallEvent] = []
        repeat {
            try await observed.append(CallFixture.next(&iterator, "\(expected)"))
        } while observed.last != expected
        return observed
    }
}
