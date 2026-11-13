import Foundation
import MsgrCore

/// The ONE production call state machine (MSGR-8.3-IOS): foreground 1:1 voice and video calls over `PeerConnecting`,
/// signaled through `CallSignaling` (the Signal session, envelope type `call`), every transition scoped to a `callId`.
/// MSGR-8.4-IOS (video: `startVideoCall`, `setCameraEnabled`, `flipCamera`), MSGR-8.5-IOS (CallKit / PushKit) and
/// MSGR-8.6-IOS (history / minimize) drive and observe THIS coordinator — `startVoiceCall` / `startVideoCall` /
/// `accept` / `hangup` / `setMuted`, `events()` and `activeSession` — rather than building a parallel one.
///
/// Invariants:
/// - A video call (MSGR-8.4-IOS) asks `CameraAuthorizing` for access when it is placed or accepted, before its peer
///   connection exists. Denied access leaves the call audio-usable with the camera `.denied`: the video track is never
///   enabled and `.camera(.on)` is never published for it. `.on` is published only after the peer connection's video
///   track was enabled AND reported its capture live (MSGR-11.42-IOS). The camera starts only after the offer /
///   answer was sent, so its cold start never delays negotiation. A voice call never touches the video seam.
/// - At most one call is active. An offer with another `callId` while one is active gets exactly ONE `busy` for that
///   `callId` (repeats are not answered again) and the active call — its peer connection, phase and tracks — is not
///   touched.
/// - An offer whose envelope timestamp is more than `staleOfferAge` (60 s) before the clock is never presented and
///   starts no media: it publishes `.missed` once per `callId`.
/// - TURN credentials are fetched (`configuration`) BEFORE the peer connection is created, so Always relay calls'
///   `.relay` policy is in force before ICE gathering: a host or server-reflexive candidate is never gathered or sent.
/// - The relayed / direct state comes ONLY from the peer connection's selected candidate pair.
/// - A matching `hangup` (either side) or `busy` ends the call: the peer connection is closed (media released) and
///   `.ended` is published. Steps for any other `callId` are ignored.
/// - Calls ring from, and go to, only accepted and unblocked direct conversations (`CallSignaling.allowsCall`).
/// - Local candidates are held until this side's offer / answer was sent; remote ones until the remote description is
///   set — so neither side ever sees a candidate for a call it does not know yet.
/// - Nothing here logs; SDPs and candidates live only in memory and in the encrypted documents.
public actor CallCoordinator: CallEnvelopeHandling {
    /// An offer older than this (envelope server timestamp vs the clock) is stale: missed, never rung.
    public static let staleOfferAge: TimeInterval = 60

    /// The peer connection configuration for a call (`video`): TURN credentials plus the relay policy.
    public typealias ConfigurationSource = @Sendable (_ video: Bool) async throws -> PeerConnectionConfiguration

    let signaling: any CallSignaling
    let peers: any PeerConnectionFactory
    let configuration: ConfigurationSource
    let camera: any CameraAuthorizing
    let ringback: any CallRingbackPlaying
    let clock: PreKeyClock
    var active: ActiveCall?
    /// Detached terminal calls may still be stopping native audio; account shutdown must join those stops too.
    var ringbackStops: [String: Task<Void, Never>] = [:]
    private(set) var isShutdown = false
    /// Call ids already answered `busy` or reported missed, so a redelivered offer is never answered twice.
    var answeredBusy: Set<String> = []
    var reportedMissed: Set<String> = []
    /// The live event subscriptions; `nonisolated` so a stream's termination handler and the tests (a test seam)
    /// reach it without an actor hop.
    nonisolated let subscribers: CallEventSubscribers

    public init(
        signaling: any CallSignaling,
        peers: any PeerConnectionFactory,
        configuration: @escaping ConfigurationSource,
        camera: any CameraAuthorizing,
        ringback: any CallRingbackPlaying = UnavailableCallRingback(),
        clock: PreKeyClock = .system,
        observers: [AsyncStream<CallEvent>.Continuation] = []
    ) {
        self.signaling = signaling
        self.peers = peers
        self.configuration = configuration
        self.camera = camera
        self.ringback = ringback
        self.clock = clock
        // MSGR-8.8-IOS: an observer registered at construction (call history) sees every event, including one a
        // push-built stack handles before any `await events()` could subscribe. `shutdown()` finishes it too.
        subscribers = CallEventSubscribers(observers)
    }

    // MARK: - Observation

    /// Every event from now on, in order. Cancelling the consuming task unsubscribes.
    public func events() -> AsyncStream<CallEvent> {
        let (stream, continuation) = AsyncStream<CallEvent>.makeStream(bufferingPolicy: .unbounded)
        guard !isShutdown else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        let subscribers = subscribers
        subscribers.add(id, continuation)
        // Synchronous, and capturing only the subscription set — never the coordinator (MSGR-371): a Task that
        // hopped onto this actor to unsubscribe could become the coordinator's LAST owner once its consumers
        // were gone, releasing it — and the database its signaling holds — on a cooperative thread at an
        // arbitrary later point (under `swift test`, racing SQLCipher's exit-time shutdown).
        continuation.onTermination = { _ in subscribers.remove(id) }
        return stream
    }

    func publish(_ event: CallEvent) {
        for continuation in subscribers.current {
            continuation.yield(event)
        }
    }

    /// The active call, if any: what a presenter (or CallKit, MSGR-8.5-IOS) shows and returns to.
    public var activeSession: CallSession? {
        active?.session
    }

    /// The active call's phase, if any.
    public var activePhase: CallPhase? {
        active?.phase
    }

    // MARK: - Outgoing

    /// Places a voice call to `peerAci`: TURN credentials, then the peer connection, then the encrypted offer.
    @discardableResult
    public func startVoiceCall(peerAci: String) async throws(CallStartFailure) -> CallSession {
        try await startCall(peerAci: peerAci, video: false)
    }

    /// Places a video call to `peerAci` (MSGR-8.4-IOS): camera access is asked in context first, then the same path
    /// as voice — TURN, a peer connection configured for video, and an encrypted offer carrying `video: true`. Denied
    /// camera access still places the call, audio-usable, with the camera `.denied`.
    @discardableResult
    public func startVideoCall(peerAci: String) async throws(CallStartFailure) -> CallSession {
        try await startCall(peerAci: peerAci, video: true)
    }

    private func startCall(peerAci: String, video: Bool) async throws(CallStartFailure) -> CallSession {
        guard !isShutdown else { throw .notAllowed }
        guard active == nil else { throw .callInProgress }
        let peer = peerAci.lowercased()
        guard await signaling.allowsCall(with: peer), !isShutdown else { throw .notAllowed }
        guard active == nil else { throw .callInProgress }
        let session = CallSession(
            callId: UUID().uuidString.lowercased(),
            peerAci: peer,
            direction: .outgoing,
            video: video
        )
        active = ActiveCall(session: session, phase: .outgoingRinging)
        // Presented at once; a call that cannot be placed follows with `.ended(.failed)`.
        publish(.outgoing(session))
        await authorizeCamera(session.callId)
        try requireActiveCall(session.callId)
        let offer: String
        do {
            try await connect(session)
            guard let connection = active?.peer, active?.session.callId == session.callId else {
                throw CallStartFailure.peerConnectionFailed
            }
            offer = try await connection.createOffer()
        } catch {
            await finish(session.callId, reason: .failed, notifyPeer: false)
            throw (error as? CallStartFailure) ?? .peerConnectionFailed
        }
        try requireActiveCall(session.callId)
        guard let content = CallContent.offer(callId: session.callId, sdp: offer, video: session.video) else {
            await finish(session.callId, reason: .failed, notifyPeer: false)
            throw .peerConnectionFailed
        }
        do throws(MessageSendFailure) {
            try await signaling.sendCall(content, to: peer)
        } catch {
            await finish(session.callId, reason: .failed, notifyPeer: false)
            throw .signalingFailed
        }
        try requireActiveCall(session.callId)
        requestRingback(session.callId)
        await localDescriptionSent(session.callId)
        try requireActiveCall(session.callId)
        // MSGR-11.42-IOS: the offer is out; now start the camera (a no-op for a voice call).
        await reconcileVideo(callId: session.callId)
        try requireActiveCall(session.callId)
        return session
    }

    // MARK: - User actions (by callId)

    /// Accepts the ringing incoming call `callId`: TURN, the peer connection, the remote offer, then the answer.
    public func accept(callId: String) async {
        guard let call = active, call.session.callId == callId, call.phase == .incomingRinging,
              let offer = call.remoteOffer else { return }
        setPhase(.connecting, callId: callId)
        // A video call asks for the camera in context, before its peer connection exists (MSGR-8.4-IOS).
        await authorizeCamera(callId)
        guard active?.session.callId == callId else { return }
        do {
            try await connect(call.session)
            guard let connection = active?.peer, active?.session.callId == callId else { return }
            try await connection.setRemoteDescription(offer, isOffer: true)
            guard active?.session.callId == callId else { return }
            await remoteDescriptionSet(callId)
            guard active?.session.callId == callId else { return }
            let answer = try await connection.createAnswer()
            guard active?.session.callId == callId else { return }
            guard let content = CallContent.answer(callId: callId, sdp: answer, video: call.session.video) else {
                throw CallStartFailure.peerConnectionFailed
            }
            try await signaling.sendCall(content, to: call.session.peerAci)
            await localDescriptionSent(callId)
            // MSGR-11.42-IOS: the answer is out; now start the camera (a no-op for a voice call).
            await reconcileVideo(callId: callId)
        } catch {
            await finish(callId, reason: .failed, notifyPeer: true)
        }
    }

    /// Ends (or declines) `callId` on this side and tells the peer.
    public func hangup(callId: String) async {
        await finish(callId, reason: .hangup, notifyPeer: true)
    }

    /// Mutes or unmutes the outgoing audio of `callId`.
    public func setMuted(_ muted: Bool, callId: String) async {
        guard var call = active, call.session.callId == callId else { return }
        call.muted = muted
        active = call
        await reconcileAudio(callId: callId)
        guard active?.session.callId == callId, active?.muted == muted else { return }
        publish(.muted(callId: callId, muted))
    }

    // MARK: - Shared steps

    /// Builds `session`'s peer connection from a freshly sourced configuration and starts consuming its events.
    private func connect(_ session: CallSession) async throws {
        let config: PeerConnectionConfiguration
        do {
            config = try await configuration(session.video)
        } catch {
            throw CallStartFailure.turnUnavailable
        }
        guard active?.session.callId == session.callId else { throw CallStartFailure.peerConnectionFailed }
        let (stream, continuation) = AsyncStream<PeerConnectionEvent>.makeStream(bufferingPolicy: .unbounded)
        let connection: any PeerConnecting
        do {
            connection = try await peers.makePeerConnection(configuration: config, events: continuation)
        } catch {
            continuation.finish()
            throw CallStartFailure.peerConnectionFailed
        }
        guard var call = active, call.session.callId == session.callId else {
            continuation.finish()
            await connection.close()
            throw CallStartFailure.peerConnectionFailed
        }
        call.peer = connection
        call.peerEvents = continuation
        let callId = session.callId
        call.eventTask = Task { [weak self] in
            for await event in stream {
                await self?.peerEvent(event, callId: callId)
            }
        }
        active = call
        await reconcileAudio(callId: session.callId)
        guard active?.session.callId == session.callId else { throw CallStartFailure.peerConnectionFailed }
        // The camera starts only once the offer / answer is out (`startCall`, `accept`): its cold start never
        // delays negotiation (MSGR-11.42-IOS).
    }

    /// Ends `callId` if it is the active call: tells the peer (`notifyPeer`), closes the peer connection (media
    /// released) and publishes `.ended`. A no-op for any other id.
    func finish(_ callId: String, reason: CallEndReason, notifyPeer: Bool) async {
        guard let call = active, call.session.callId == callId else { return }
        active = nil
        call.eventTask?.cancel()
        call.peerEvents?.finish()
        await ringbackStop(for: call)?.value
        ringbackStops[callId] = nil
        if call.ringbackPlaying {
            publish(.ringback(callId: callId, false))
        }
        await call.peer?.close()
        if notifyPeer, let hangup = CallContent.hangup(callId: callId, video: call.session.video) {
            try? await signaling.sendCall(hangup, to: call.session.peerAci)
        }
        publish(.ended(callId: callId, reason))
    }

    func setPhase(_ phase: CallPhase, callId: String) {
        guard var call = active, call.session.callId == callId, call.phase != phase else { return }
        call.phase = phase
        active = call
        publish(.phase(callId: callId, phase))
    }

    /// This side's offer / answer is out: trickle the candidates gathered meanwhile, then every later one at once.
    func localDescriptionSent(_ callId: String) async {
        guard var call = active, call.session.callId == callId else { return }
        call.localDescriptionSent = true
        let held = call.pendingLocal
        call.pendingLocal = []
        active = call
        await sendCandidates(held, call: call.session)
    }

    /// The peer's offer / answer is set: add the candidates it trickled meanwhile.
    func remoteDescriptionSet(_ callId: String) async {
        guard var call = active, call.session.callId == callId else { return }
        call.remoteDescriptionSet = true
        let held = call.pendingRemote
        call.pendingRemote = []
        active = call
        for candidate in held {
            try? await call.peer?.addCandidate(candidate)
        }
    }

    func sendCandidates(_ candidates: [CallContent.Candidate], call session: CallSession) async {
        guard !candidates.isEmpty,
              let content = CallContent.ice(callId: session.callId, candidates: candidates, video: session.video)
        else { return }
        try? await signaling.sendCall(content, to: session.peerAci)
    }

    /// One event of `callId`'s peer connection, in order.
    private func peerEvent(_ event: PeerConnectionEvent, callId: String) async {
        guard var call = active, call.session.callId == callId else { return }
        switch event {
        case let .localCandidate(candidate):
            if call.localDescriptionSent {
                await sendCandidates([candidate], call: call.session)
            } else {
                call.pendingLocal.append(candidate)
                active = call
            }
        case let .selectedCandidatePair(localType, remoteType):
            let transport = CallTransportState(localCandidateType: localType, remoteCandidateType: remoteType)
            guard transport != call.transport else { return }
            call.transport = transport
            active = call
            publish(.transport(callId: callId, transport))
        case .state(.connecting):
            setPhase(.connecting, callId: callId)
        case .state(.connected):
            await stopRingback(callId)
            setPhase(.connected, callId: callId)
        case .state(.failed):
            await finish(callId, reason: .failed, notifyPeer: true)
        }
    }
}

extension CallCoordinator {
    /// The production configuration source: `turn`'s (cached) credentials, and the relay policy read from
    /// `alwaysRelay` — the persisted Always relay calls preference — each time a peer connection is about to be built.
    public static func configurationSource(
        turn: TurnCredentialCache,
        alwaysRelay: @escaping @Sendable () -> Bool
    ) -> ConfigurationSource {
        { video in
            let credentials = try await turn.credentials()
            return PeerConnectionConfiguration.make(turn: credentials, alwaysRelay: alwaysRelay(), video: video)
        }
    }

    private func requireActiveCall(_ callId: String) throws(CallStartFailure) {
        guard active?.session.callId == callId else { throw .peerConnectionFailed }
    }

    /// An account teardown is terminal; suspended work can never reopen this coordinator.
    public func shutdown() async {
        guard !isShutdown else {
            await waitForRingbackStops()
            return
        }
        isShutdown = true
        if let callId = active?.session.callId {
            // Account revocation must finish locally without waiting on the old credential's network.
            await finish(callId, reason: .hangup, notifyPeer: false)
        }
        await waitForRingbackStops()
        for continuation in subscribers.removeAll() {
            continuation.finish()
        }
    }

    /// Apply the latest intent after every suspension, including mute requests made before a peer exists.
    private func reconcileAudio(callId: String) async {
        while let call = active, call.session.callId == callId, let peer = call.peer {
            let muted = call.muted
            await peer.setAudioEnabled(!muted)
            guard let current = active, current.session.callId == callId else { return }
            if current.muted == muted {
                return
            }
        }
    }
}
