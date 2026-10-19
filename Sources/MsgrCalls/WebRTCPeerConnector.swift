#if os(iOS)
    import AVFoundation
    import Foundation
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
            connection.attach(peer: peer, audio: audio)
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
        private let events: AsyncStream<PeerConnectionEvent>.Continuation

        init(events: AsyncStream<PeerConnectionEvent>.Continuation) {
            self.events = events
        }

        func attach(peer: RTCPeerConnection, audio: RTCAudioTrack) {
            lock.withLock {
                self.peer = peer
                self.audio = audio
                audioLease = WebRTCAudio.ownership.acquire()
            }
        }

        private var connection: RTCPeerConnection? {
            lock.withLock { peer }
        }

        private static var audioOnly: RTCMediaConstraints {
            RTCMediaConstraints(
                mandatoryConstraints: [kRTCMediaConstraintsOfferToReceiveAudio: kRTCMediaConstraintsValueTrue],
                optionalConstraints: nil
            )
        }

        // MARK: PeerConnecting

        func createOffer() async throws -> String {
            guard let peer = connection else { throw Failure.description }
            let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
                peer.offer(for: Self.audioOnly) { description, error in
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
            let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
                peer.answer(for: Self.audioOnly) { description, error in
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

        func close() async {
            let closing = lock.withLock {
                defer {
                    peer = nil
                    audio = nil
                    audioLease = nil
                }
                return (peer, audioLease)
            }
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
