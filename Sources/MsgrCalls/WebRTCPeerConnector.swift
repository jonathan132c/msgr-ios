#if os(iOS)
    import AVFoundation
    import Foundation
    import MsgrCore
    import MsgrProtocol
    @preconcurrency import WebRTC

    /// The iOS-only media stack behind `PeerConnecting` (MSGR-8.3-IOS): one `RTCPeerConnectionFactory` per process,
    /// unified-plan peer connections whose `iceTransportPolicy` comes from the configuration built BEFORE the
    /// connection exists (Always relay calls → `.relay`, so host and server-reflexive candidates are never gathered),
    /// Opus audio
    /// (WebRTC's default voice codec) through `RTCAudioSession`, and DTLS-SRTP — WebRTC's default, never disabled here
    /// (no `DtlsSrtpKeyAgreement` constraint is ever set). WebRTC's DTLS-SRTP is a MEDIA-transport cipher only; message
    /// and key cryptography stay LibSignalClient's, and the SDP carrying the DTLS fingerprint travels only inside the
    /// Signal-encrypted `call` content.
    ///
    /// Lives in the project.yml-only MsgrCalls target (stasel/WebRTC pinned there), so SwiftPM never links WebRTC and
    /// `swift test` stays macOS- and simulator-free. Nothing here logs an SDP, a candidate or a credential.
    public final class WebRTCPeerConnections: PeerConnectionFactory, @unchecked Sendable {
        /// The process's one factory (SSL initialised once).
        public static let shared = WebRTCPeerConnections()

        private let factory: RTCPeerConnectionFactory

        private init() {
            RTCInitializeSSL()
            factory = RTCPeerConnectionFactory(
                encoderFactory: RTCDefaultVideoEncoderFactory(),
                decoderFactory: RTCDefaultVideoDecoderFactory()
            )
        }

        public func makePeerConnection(
            configuration: PeerConnectionConfiguration,
            events: AsyncStream<PeerConnectionEvent>.Continuation
        ) async throws -> any PeerConnecting {
            let rtc = RTCConfiguration()
            rtc.sdpSemantics = .unifiedPlan
            rtc.iceServers = configuration.iceServers.map {
                RTCIceServer(urlStrings: $0.uris, username: $0.username, credential: $0.credential)
            }
            rtc.iceTransportPolicy = configuration.iceTransportPolicy == .relay ? .relay : .all
            rtc.continualGatheringPolicy = .gatherContinually
            let connection = WebRTCPeerConnection(events: events)
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            guard let peer = factory.peerConnection(with: rtc, constraints: constraints, delegate: connection) else {
                throw WebRTCPeerConnection.Failure.creation
            }
            let audio = factory.audioTrack(
                with: factory.audioSource(with: constraints),
                trackId: "audio0"
            )
            // The coordinator applies the latest mute intent before creating an offer or answer.
            audio.isEnabled = false
            peer.add(audio, streamIds: ["msgr0"])
            // MSGR-8.4-IOS: a video call adds ONE camera track (disabled; the coordinator enables it once camera access
            // is granted) on its own sendrecv transceiver, so the peer's video arrives on the same transceiver's
            // receiver. H.264 comes from RTCDefaultVideoEncoderFactory, which lists it first on iOS.
            var video: WebRTCVideoCapture?
            if configuration.video {
                let source = factory.videoSource()
                let track = factory.videoTrack(with: source, trackId: "video0")
                track.isEnabled = false
                peer.add(track, streamIds: ["msgr0"])
                video = WebRTCVideoCapture(source: source, track: track)
            }
            connection.attach(peer: peer, audio: audio, video: video)
            return connection
        }
    }

    /// One `RTCPeerConnection`, its local audio track and the event stream its delegate callbacks feed.
    final class WebRTCPeerConnection: NSObject, PeerConnecting, RTCPeerConnectionDelegate, @unchecked Sendable {
        enum Failure: Error {
            case creation
            case description
        }

        private let lock = NSLock()
        private var peer: RTCPeerConnection?
        private var audio: RTCAudioTrack?
        private var audioLease: UUID?
        private var video: WebRTCVideoCapture?
        private let events: AsyncStream<PeerConnectionEvent>.Continuation
        /// This connection's identity in `WebRTCVideoTracks`, so a late close never clears another call's renderers.
        private let videoOwner = UUID()

        init(events: AsyncStream<PeerConnectionEvent>.Continuation) {
            self.events = events
        }

        func attach(peer: RTCPeerConnection, audio: RTCAudioTrack, video: WebRTCVideoCapture?) {
            lock.withLock {
                self.peer = peer
                self.audio = audio
                self.video = video
                audioLease = WebRTCAudio.ownership.acquire()
            }
            guard let video else { return }
            // The video transceiver's receiver carries the peer's video (unified plan: the transceiver addTrack made
            // is the one the remote description binds to).
            let remote = peer.transceivers.first { $0.mediaType == .video }?.receiver.track as? RTCVideoTrack
            WebRTCVideoTracks.publish(owner: videoOwner, local: video.track, remote: remote)
        }

        private var connection: RTCPeerConnection? {
            lock.withLock { peer }
        }

        private var capture: WebRTCVideoCapture? {
            lock.withLock { video }
        }

        /// Audio only for a voice call; audio and video for a video call.
        private var mediaConstraints: RTCMediaConstraints {
            var mandatory = [kRTCMediaConstraintsOfferToReceiveAudio: kRTCMediaConstraintsValueTrue]
            if capture != nil {
                mandatory[kRTCMediaConstraintsOfferToReceiveVideo] = kRTCMediaConstraintsValueTrue
            }
            return RTCMediaConstraints(mandatoryConstraints: mandatory, optionalConstraints: nil)
        }

        // MARK: PeerConnecting

        func createOffer() async throws -> String {
            guard let peer = connection else { throw Failure.description }
            let constraints = mediaConstraints
            let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
                peer.offer(for: constraints) { description, error in
                    if let description, error == nil {
                        continuation.resume(returning: description)
                    } else {
                        continuation.resume(throwing: Failure.description)
                    }
                }
            }
            try await setLocal(offer, on: peer)
            return offer.sdp
        }

        func createAnswer() async throws -> String {
            guard let peer = connection else { throw Failure.description }
            let constraints = mediaConstraints
            let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
                peer.answer(for: constraints) { description, error in
                    if let description, error == nil {
                        continuation.resume(returning: description)
                    } else {
                        continuation.resume(throwing: Failure.description)
                    }
                }
            }
            try await setLocal(answer, on: peer)
            return answer.sdp
        }

        func setRemoteDescription(_ sdp: String, isOffer: Bool) async throws {
            guard let peer = connection else { throw Failure.description }
            let description = RTCSessionDescription(type: isOffer ? .offer : .answer, sdp: sdp)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                peer.setRemoteDescription(description) { error in
                    if error == nil {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: Failure.description)
                    }
                }
            }
        }

        func addCandidate(_ candidate: CallContent.Candidate) async throws {
            guard let peer = connection else { throw Failure.description }
            let ice = RTCIceCandidate(
                sdp: candidate.candidate,
                sdpMLineIndex: Int32(clamping: candidate.sdpMLineIndex),
                sdpMid: candidate.sdpMid
            )
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                peer.add(ice) { error in
                    if error == nil {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: Failure.description)
                    }
                }
            }
        }

        func setAudioEnabled(_ enabled: Bool) async {
            lock.withLock { audio?.isEnabled = enabled }
        }

        /// MSGR-8.4-IOS: starts (or stops, releasing the camera) the capturer and enables (or disables) the track.
        /// MSGR-11.42-IOS: returns whether the capture is live — `false` after a stop, without a video track, or when
        /// the camera could not start.
        func setVideoEnabled(_ enabled: Bool) async -> Bool {
            guard let capture else { return false }
            if enabled {
                return await capture.start()
            }
            await capture.stop()
            return false
        }

        /// MSGR-8.4-IOS: Flip camera — a running capturer restarts on the other device.
        func setCameraFacing(_ facing: CameraFacing) async {
            await capture?.select(facing)
        }

        func close() async {
            let closing = lock.withLock {
                defer {
                    peer = nil
                    audio = nil
                    audioLease = nil
                    video = nil
                }
                return (peer, audioLease, video)
            }
            // Capture first: the camera is released before the connection goes, and the renderers let go of both
            // tracks, so a second call starts with no capture session or renderer left over. `close` (not `stop`) also
            // refuses a `setVideoEnabled(true)` still in flight, so a hangup during camera start-up leaves no session.
            await closing.2?.close()
            WebRTCVideoTracks.clear(owner: videoOwner)
            closing.0?.close()
            events.finish()
            if let lease = closing.1 {
                WebRTCAudio.ownership.release(lease)
            }
        }

        private func setLocal(_ description: RTCSessionDescription, on peer: RTCPeerConnection) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                peer.setLocalDescription(description) { error in
                    if error == nil {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: Failure.description)
                    }
                }
            }
        }

        // MARK: RTCPeerConnectionDelegate

        func peerConnection(_: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
            events.yield(.localCandidate(CallContent.Candidate(
                candidate: candidate.sdp,
                sdpMLineIndex: Int(candidate.sdpMLineIndex),
                sdpMid: candidate.sdpMid
            )))
        }

        func peerConnection(_: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
            switch newState {
            case .checking, .new:
                events.yield(.state(.connecting))
            case .connected, .completed:
                events.yield(.state(.connected))
            case .failed, .closed:
                events.yield(.state(.failed))
            default:
                break
            }
        }

        func peerConnection(
            _: RTCPeerConnection,
            didChangeLocalCandidate local: RTCIceCandidate,
            remoteCandidate remote: RTCIceCandidate,
            lastReceivedMs _: Int32,
            changeReason _: String
        ) {
            events.yield(.selectedCandidatePair(
                localType: Self.candidateType(local.sdp),
                remoteType: Self.candidateType(remote.sdp)
            ))
        }

        func peerConnection(_: RTCPeerConnection, didChange _: RTCSignalingState) {}
        func peerConnection(_: RTCPeerConnection, didAdd _: RTCMediaStream) {}
        func peerConnection(_: RTCPeerConnection, didRemove _: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_: RTCPeerConnection) {}
        func peerConnection(_: RTCPeerConnection, didChange _: RTCIceGatheringState) {}
        func peerConnection(_: RTCPeerConnection, didRemove _: [RTCIceCandidate]) {}
        func peerConnection(_: RTCPeerConnection, didOpen _: RTCDataChannel) {}

        /// The `typ` of an ICE candidate line (`host`, `srflx`, `prflx`, `relay`); empty when absent.
        static func candidateType(_ line: String) -> String {
            let fields = line.split(separator: " ")
            guard let index = fields.firstIndex(of: "typ"), fields.indices.contains(index + 1) else { return "" }
            return String(fields[index + 1])
        }
    }

    /// The shared `RTCAudioSession`: play-and-record in voice-chat mode while a call is up (MSGR-8.5-IOS moves the
    /// activation under CallKit's `didActivate`).
    enum WebRTCAudio {
        static let ownership = CallAudioSessionOwnership(activate: { activate() }, deactivate: { deactivate() })

        static func activate() {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.setCategory(.playAndRecord, with: [.allowBluetooth])
            try? session.setMode(.voiceChat)
            try? session.setActive(true)
        }

        static func deactivate() {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.setActive(false)
        }
    }
#endif
