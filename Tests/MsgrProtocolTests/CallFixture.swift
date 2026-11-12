import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// A peer connection that records every call the coordinator makes on it and reports only what a test scripts
/// (MSGR-8.3-IOS). No WebRTC: the SDPs are canned strings that a test searches the relay-visible bytes for.
final class FakePeerConnection: PeerConnecting, @unchecked Sendable {
    enum Call: Equatable {
        case createOffer
        case createAnswer
        case setRemoteDescription(String, isOffer: Bool)
        case addCandidate(CallContent.Candidate)
        case setAudioEnabled(Bool)
        /// MSGR-8.4-IOS: the outgoing video track (and its capture session) enabled or disabled.
        case setVideoEnabled(Bool)
        /// MSGR-8.4-IOS: the capture camera selected.
        case setCameraFacing(CameraFacing)
        case close
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    let configuration: PeerConnectionConfiguration
    let offerSDP: String
    let answerSDP: String
    private let events: AsyncStream<PeerConnectionEvent>.Continuation
    /// The factory's capture-session ledger (MSGR-8.4-IOS): a session opens on `setVideoEnabled(true)` and is released
    /// by `setVideoEnabled(false)` or `close()`, as the real capturer is.
    private let captures: CaptureLedger?
    private var capturing = false

    init(
        configuration: PeerConnectionConfiguration,
        events: AsyncStream<PeerConnectionEvent>.Continuation,
        offerSDP: String,
        answerSDP: String,
        captures: CaptureLedger? = nil
    ) {
        self.configuration = configuration
        self.events = events
        self.offerSDP = offerSDP
        self.answerSDP = answerSDP
        self.captures = captures
    }

    /// Whether this connection holds a capture session now.
    var isCapturing: Bool {
        lock.withLock { capturing }
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    /// Reports `event` as the real connection would (a gathered candidate, the selected pair, a state).
    func emit(_ event: PeerConnectionEvent) {
        events.yield(event)
    }

    private func record(_ call: Call) {
        lock.withLock { recorded.append(call) }
    }

    func createOffer() async throws -> String {
        record(.createOffer)
        return offerSDP
    }

    func createAnswer() async throws -> String {
        record(.createAnswer)
        return answerSDP
    }

    func setRemoteDescription(_ sdp: String, isOffer: Bool) async throws {
        record(.setRemoteDescription(sdp, isOffer: isOffer))
    }

    func addCandidate(_ candidate: CallContent.Candidate) async throws {
        record(.addCandidate(candidate))
    }

    func setAudioEnabled(_ enabled: Bool) async {
        record(.setAudioEnabled(enabled))
    }

    /// MSGR-11.42-IOS: whether enabling the video can start a capture (a real capturer cannot when no camera matches
    /// the selected position or it has no usable format). Scriptable mid-call; defaults to the factory's.
    var videoStartSucceeds: Bool {
        get { lock.withLock { startSucceeds } }
        set { lock.withLock { startSucceeds = newValue } }
    }

    private var startSucceeds = true

    func setVideoEnabled(_ enabled: Bool) async -> Bool {
        record(.setVideoEnabled(enabled))
        let live = enabled && videoStartSucceeds
        setCapturing(live)
        return live
    }

    func setCameraFacing(_ facing: CameraFacing) async {
        record(.setCameraFacing(facing))
    }

    func close() async {
        record(.close)
        setCapturing(false)
    }

    private func setCapturing(_ on: Bool) {
        let changed = lock.withLock {
            defer { capturing = on }
            return capturing != on
        }
        guard changed else { return }
        if on {
            captures?.opened()
        } else {
            captures?.released()
        }
    }
}

/// Counts live capture sessions across every connection a factory built (MSGR-8.4-IOS), and the most ever alive at
/// once — the "a second call creates no duplicate capture session" signal.
final class CaptureLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var live = 0
    private var peak = 0
    private var opens = 0

    var liveSessions: Int {
        lock.withLock { live }
    }

    var peakSessions: Int {
        lock.withLock { peak }
    }

    var openedSessions: Int {
        lock.withLock { opens }
    }

    func opened() {
        lock.withLock {
            live += 1
            opens += 1
            peak = max(peak, live)
        }
    }

    func released() {
        lock.withLock { live -= 1 }
    }
}

/// Answers camera access as scripted (MSGR-8.4-IOS) and counts the asks; `answers` are used in order, the last one
/// repeating.
final class ScriptedCamera: CameraAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Bool]
    private var asked = 0

    init(_ answers: Bool...) {
        self.answers = answers.isEmpty ? [true] : answers
    }

    var asks: Int {
        lock.withLock { asked }
    }

    func requestCameraAccess() async -> Bool {
        lock.withLock {
            asked += 1
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
    }
}

/// Builds `FakePeerConnection`s and keeps every one (and its configuration), so a test can assert how many peer
/// connections — media — a path started.
final class FakePeerFactory: PeerConnectionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var built: [FakePeerConnection] = []
    let offerSDP: String
    let answerSDP: String
    /// Every connection's capture sessions (MSGR-8.4-IOS).
    let captures = CaptureLedger()
    /// Whether the connections it builds can start a capture (MSGR-11.42-IOS).
    let videoStartSucceeds: Bool

    init(
        offerSDP: String = CallFixture.offerSDP,
        answerSDP: String = CallFixture.answerSDP,
        videoStartSucceeds: Bool = true
    ) {
        self.offerSDP = offerSDP
        self.answerSDP = answerSDP
        self.videoStartSucceeds = videoStartSucceeds
    }

    var peers: [FakePeerConnection] {
        lock.withLock { built }
    }

    func makePeerConnection(
        configuration: PeerConnectionConfiguration,
        events: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting {
        let peer = FakePeerConnection(
            configuration: configuration,
            events: events,
            offerSDP: offerSDP,
            answerSDP: answerSDP,
            captures: captures
        )
        peer.videoStartSucceeds = videoStartSucceeds
        lock.withLock { built.append(peer) }
        return peer
    }
}

/// Records every call step `EnvelopeProcessor` hands over, then forwards it (to the production coordinator, or
/// nowhere).
final class RecordingCallHandler: CallEnvelopeHandling, @unchecked Sendable {
    private let lock = NSLock()
    private var received: [IncomingCallSignal] = []
    let forward: (any CallEnvelopeHandling)?

    init(forwardingTo forward: (any CallEnvelopeHandling)? = nil) {
        self.forward = forward
    }

    var signals: [IncomingCallSignal] {
        lock.withLock { received }
    }

    func receive(_ signal: IncomingCallSignal) async {
        lock.withLock { received.append(signal) }
        await forward?.receive(signal)
    }
}

enum CallFixture {
    /// Canned SDPs carrying a DTLS fingerprint line, so a test can prove the relay never sees either.
    static let offerSDP = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\na=fingerprint:sha-256 OF:FE:R0\r\n"
        + "m=audio 9 RTP/SAVPF 111\r\n"
    static let answerSDP = "v=0\r\no=- 3 4 IN IP4 127.0.0.1\r\na=fingerprint:sha-256 AN:SW:ER\r\n"
        + "m=audio 9 RTP/SAVPF 111\r\n"

    static let turnJSON = #"{"username":"1800003600:a","password":"c2VjcmV0","ttl":3600,"#
        + #""uris":["turn:turn.example:3478?transport=udp","turns:turn.example:5349?transport=tcp"]}"#
    static let turnURIs = ["turn:turn.example:3478?transport=udp", "turns:turn.example:5349?transport=tcp"]
    static let turnRoute = "GET /v1/calling/turn"

    static func candidate(_ index: Int) -> CallContent.Candidate {
        CallContent.Candidate(
            candidate: "candidate:\(index) 1 udp 41885439 203.0.113.\(index) 3478 typ relay raddr 0.0.0.0 rport 0",
            sdpMLineIndex: 0,
            sdpMid: "0"
        )
    }

    /// The production coordinator over `party`'s sender and TURN route, installed as its processor's call handler
    /// (behind a recorder).
    static func coordinator(
        for party: MessagingParty,
        peers: FakePeerFactory,
        alwaysRelay: Bool = false,
        camera: ScriptedCamera = ScriptedCamera(true),
        ringback: any CallRingbackPlaying = UnavailableCallRingback(),
        clock: PreKeyClock = .system
    ) async -> (coordinator: CallCoordinator, recorder: RecordingCallHandler) {
        party.server.on(turnRoute, .json(200, turnJSON))
        let coordinator = CallCoordinator(
            signaling: party.sender,
            peers: peers,
            configuration: CallCoordinator.configurationSource(
                turn: TurnCredentialCache(client: party.server.client, clock: clock),
                alwaysRelay: { alwaysRelay }
            ),
            camera: camera,
            ringback: ringback,
            clock: clock
        )
        let recorder = RecordingCallHandler(forwardingTo: coordinator)
        await party.processor.setCallHandler(recorder)
        return (coordinator, recorder)
    }

    /// Every envelope `sender` submitted to `recipient`, oldest first.
    static func envelopes(from sender: MessagingParty, to recipient: MessagingParty) throws -> [IncomingEnvelope] {
        try sender.batches(to: recipient.aci).map {
            try MessagingFixture.envelope($0, from: sender, toDevice: recipient.deviceId)
        }
    }

    /// Whether any relay-visible byte of `sender`'s batches to `recipient` contains `needle`.
    static func relayCanSee(
        _ needle: String,
        from sender: MessagingParty,
        to recipient: MessagingParty
    ) throws -> Bool {
        try sender.batches(to: recipient.aci).contains { batch in
            batch.messages.contains { $0.content.range(of: Data(needle.utf8)) != nil }
        }
    }

    /// The next event on `iterator`, or a failure named `what` after `seconds` (never a fixed sleep before asserting).
    static func next(
        _ iterator: inout AsyncStream<CallEvent>.Iterator,
        _ what: String,
        seconds: Double = 10
    ) async throws -> CallEvent {
        let box = IteratorBox(iterator)
        let event = try await withThrowingTaskGroup(of: CallEvent?.self) { group -> CallEvent? in
            group.addTask { await box.next() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = try await group.next()
            group.cancelAll()
            guard let first else { return nil }
            return first
        }
        iterator = box.iterator
        return try XCTUnwrap(event, "timed out waiting for \(what)")
    }
}

/// Lets a task group advance an `AsyncStream` iterator (a value type) and hand it back.
private final class IteratorBox: @unchecked Sendable {
    var iterator: AsyncStream<CallEvent>.Iterator

    init(_ iterator: AsyncStream<CallEvent>.Iterator) {
        self.iterator = iterator
    }

    func next() async -> CallEvent? {
        await iterator.next()
    }
}
