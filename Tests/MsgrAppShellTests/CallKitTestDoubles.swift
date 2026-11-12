import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// The system call UI, recorded (MSGR-8.5-IOS): every report and transaction `CallKitBridge` asks of CallKit, in order.
@MainActor
final class RecordingCallSystem: CallSystemReporting {
    enum Report: Equatable {
        case incoming(UUID, CallSystemUpdate)
        case unavailable
        case update(UUID, CallSystemUpdate)
        case start(UUID, CallSystemUpdate)
        case connected(UUID)
        case ended(UUID, CallSystemEndReason)
        case muted(UUID, Bool)
        case answer(UUID)
        case end(UUID)
    }

    private(set) var reports: [Report] = []

    /// The UUIDs of every incoming report — a repeated push must not add a new one.
    var incomingUUIDs: [UUID] {
        reports.compactMap { report in
            if case let .incoming(uuid, _) = report {
                return uuid
            }
            return nil
        }
    }

    var endings: [Report] {
        reports.filter { report in
            if case .ended = report {
                return true
            }
            return false
        }
    }

    func reportIncoming(_ uuid: UUID, update: CallSystemUpdate) {
        reports.append(.incoming(uuid, update))
    }

    func reportUnavailable() {
        reports.append(.unavailable)
    }

    func reportUpdate(_ uuid: UUID, update: CallSystemUpdate) {
        reports.append(.update(uuid, update))
    }

    func requestStart(_ uuid: UUID, update: CallSystemUpdate) {
        reports.append(.start(uuid, update))
    }

    func reportConnected(_ uuid: UUID) {
        reports.append(.connected(uuid))
    }

    func reportEnded(_ uuid: UUID, reason: CallSystemEndReason) {
        reports.append(.ended(uuid, reason))
    }

    func requestMuted(_ muted: Bool, uuid: UUID) {
        reports.append(.muted(uuid, muted))
    }

    func requestAnswer(_ uuid: UUID) {
        reports.append(.answer(uuid))
    }

    func requestEnd(_ uuid: UUID) {
        reports.append(.end(uuid))
    }
}

/// The media stack's audio switch, recorded in order.
final class RecordingCallAudio: CallAudioSessionControlling, @unchecked Sendable {
    enum Step: Equatable {
        case systemOwned
        case activated
        case deactivated
        case stopped
    }

    private let lock = NSLock()
    private var recorded: [Step] = []

    var steps: [Step] {
        lock.withLock { recorded }
    }

    /// The steps that switch audio (`useSystemActivation` is configuration, not audio).
    var audioSteps: [Step] {
        steps.filter { $0 != .systemOwned }
    }

    func useSystemActivation() {
        lock.withLock { recorded.append(.systemOwned) }
    }

    func systemActivated() {
        lock.withLock { recorded.append(.activated) }
    }

    func systemDeactivated() {
        lock.withLock { recorded.append(.deactivated) }
    }

    func stopCallAudio() {
        lock.withLock { recorded.append(.stopped) }
    }
}

/// Records every call step the coordinator sends; every peer may be called.
final class RecordingCallSignaling: CallSignaling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CallContent] = []

    var sent: [CallContent.SignalType] {
        lock.withLock { recorded.map(\.type) }
    }

    func sendCall(_ call: CallContent, to _: String) async throws(MessageSendFailure) {
        lock.withLock { recorded.append(call) }
    }

    func allowsCall(with _: String) async -> Bool {
        true
    }
}

/// Peer connections that do nothing; the test scripts their events and reads their audio-track calls.
final class InertCallPeers: PeerConnectionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var streams: [AsyncStream<PeerConnectionEvent>.Continuation] = []
    private var audio: [Bool] = []
    private var made = 0

    var audioEnabled: [Bool] {
        lock.withLock { audio }
    }

    var connections: Int {
        lock.withLock { made }
    }

    func emit(_ event: PeerConnectionEvent) {
        lock.withLock { streams.last }?.yield(event)
    }

    func makePeerConnection(
        configuration _: PeerConnectionConfiguration,
        events: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        lock.withLock {
            streams.append(events)
            made += 1
        }
        return InertCallPeer { [weak self] enabled in
            guard let self else { return }
            lock.withLock { audio.append(enabled) }
        }
    }
}

private struct InertCallPeer: PeerConnecting {
    let onAudio: @Sendable (Bool) -> Void

    func createOffer() async throws -> String {
        "v=0"
    }

    func createAnswer() async throws -> String {
        "v=0"
    }

    func setRemoteDescription(_: String, isOffer _: Bool) async throws {}
    func addCandidate(_: CallContent.Candidate) async throws {}
    func setAudioEnabled(_ enabled: Bool) async {
        onAudio(enabled)
    }

    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        enabled
    }

    func setCameraFacing(_: CameraFacing) async {}
    func close() async {}
}

/// Every event a coordinator publishes from subscription on, in order.
final class CallEventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CallEvent] = []
    private var task: Task<Void, Never>?

    static func start(_ coordinator: CallCoordinator) async -> CallEventCollector {
        let collector = CallEventCollector()
        let events = await coordinator.events()
        let task = Task { [weak collector] in
            for await event in events {
                collector?.append(event)
            }
        }
        collector.lock.withLock { collector.task = task }
        return collector
    }

    var events: [CallEvent] {
        lock.withLock { recorded }
    }

    func missed(_ callId: String) -> Int {
        events.filter { event in
            if case let .missed(id, _, _, _) = event {
                return id == callId
            }
            return false
        }.count
    }

    private func append(_ event: CallEvent) {
        lock.withLock { recorded.append(event) }
    }

    deinit { task?.cancel() }
}

/// Camera access always granted.
struct GrantedCallCamera: CameraAuthorizing {
    func requestCameraAccess() async -> Bool {
        true
    }
}

/// A one-shot gate a test opens; `wait()` suspends until it is (never a sleep).
final class CallTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                guard !open else { return true }
                waiters.append(continuation)
                return false
            }
            if resume {
                continuation.resume()
            }
        }
    }

    func release() {
        let pending = lock.withLock {
            open = true
            defer { waiters = [] }
            return waiters
        }
        pending.forEach { $0.resume() }
    }
}

/// UUIDs a test can name: 1, 2, 3 … in the order the bridge asks for them.
@MainActor
final class SequentialUUIDs {
    private var next = 0

    func make() -> UUID {
        next += 1
        return Self.uuid(next)
    }

    static func uuid(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index)) ?? UUID()
    }
}

enum CallKitFixture {
    static let peer = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
    static let peerName = "Mara Okafor"
    static let named = CallSystemUpdate(displayName: peerName, hasVideo: false)
    static let placeholder = CallSystemUpdate(displayName: CallKitBridge.placeholderName, hasVideo: false)

    /// An offer step from `peer`, `age` seconds before `clock`.
    static func offer(callId: String, age: TimeInterval, clock: TestClock) throws -> IncomingCallSignal {
        try IncomingCallSignal(
            sourceAci: peer,
            sourceDeviceId: 1,
            serverTimestamp: clock.milliseconds - Int64(age * 1000),
            content: XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: "v=0"))
        )
    }

    /// A step of `type` for `callId` from `peer`, now.
    static func step(
        _ type: CallContent.SignalType,
        callId: String,
        reason: String? = nil,
        clock: TestClock
    ) throws -> IncomingCallSignal {
        try IncomingCallSignal(
            sourceAci: peer,
            sourceDeviceId: 1,
            serverTimestamp: clock.milliseconds,
            content: XCTUnwrap(CallContent(callId: callId, type: type, reason: reason))
        )
    }

    /// The production coordinator over recording signaling and inert peers, its clock pinned to `clock`.
    static func coordinator(
        signaling: RecordingCallSignaling,
        peers: InertCallPeers,
        clock: TestClock,
        ringback: any CallRingbackPlaying = UnavailableCallRingback()
    ) -> CallCoordinator {
        CallCoordinator(
            signaling: signaling,
            peers: peers,
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: GrantedCallCamera(),
            ringback: ringback,
            clock: PreKeyClock { clock.now }
        )
    }

    static func newCallId() -> String {
        UUID().uuidString.lowercased()
    }
}

/// Reports actual playback through the same adapter contract as the iOS player, with a controlled stop boundary.
final class RecordingCallRingback: CallRingbackPlaying, @unchecked Sendable {
    let started = XCTestExpectation(description: "shell fake confirms repeating playback")
    let stopping = XCTestExpectation(description: "shell stop reached the native boundary")
    let stopGate: CallTestGate?
    private let lock = NSLock()
    private var playing: Set<String> = []
    private var invalidated: Set<String> = []
    private var continuations: [String: AsyncStream<Bool>.Continuation] = [:]
    private var starts = 0

    init(stopGate: CallTestGate? = nil) {
        self.stopGate = stopGate
    }

    var live: Set<String> {
        lock.withLock { playing }
    }

    var startCount: Int {
        lock.withLock { starts }
    }

    func start(callId: String, video _: Bool, playback: AsyncStream<Bool>.Continuation) async {
        lock.withLock {
            guard !invalidated.contains(callId) else {
                playback.finish()
                return
            }
            starts += 1
            playing.insert(callId)
            continuations[callId] = playback
            playback.yield(true)
            started.fulfill()
        }
    }

    func stop(callId: String) async {
        lock.withLock { _ = invalidated.insert(callId) }
        stopping.fulfill()
        await stopGate?.wait()
        lock.withLock {
            playing.remove(callId)
            continuations[callId]?.yield(false)
            continuations[callId]?.finish()
            continuations[callId] = nil
        }
    }
}

/// Waits for `condition`, bounded at 5 s, polling the main actor's own state (never a fixed sleep before asserting).
@MainActor
func waitForCallKit(_ what: String, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() {
        guard Date() < deadline else {
            return XCTFail("timed out waiting for \(what)")
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}
