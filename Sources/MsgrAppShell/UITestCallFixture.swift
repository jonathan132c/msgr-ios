#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrCore
    import MsgrDesign
    import MsgrProtocol
    import MsgrStorage

    /// DEBUG-only (MSGR-8.3-IOS): the call path of a UI-test launch. The REAL `CallCoordinator` and
    /// `CallPresentation` run over scripted signaling (nothing is sent; every peer may be called) and a scripted peer
    /// connection that "connects" right after its offer and reports the selected candidate pair `-msgr-ui-test-call
    /// relay|direct` names (relay by default). MSGR-8.4-IOS: camera access is scripted by `-msgr-ui-test-camera
    /// granted|denied` (granted by default) — simulators have no camera, so a video call's tiles draw initials and the
    /// scripted peer only acknowledges the camera and flip steps. No network, no TURN fetch, no WebRTC, no capture
    /// device. MSGR-8.6-IOS: it counts the peer connections its factory builds and can script the peer's hangup
    /// (`UITestCallProbeView`). Never built in Release.
    enum UITestCallFixture {
        static let argument = "-msgr-ui-test-call"
        static let cameraArgument = "-msgr-ui-test-camera"

        /// Whether the launch asked for the call fixture's pair type (any UI-test launch gets the fixture's calls).
        static var isRequested: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains(argument)
        }

        /// The ICE candidate type the scripted connection's selected pair reports: `relay` or `host`.
        static var candidateType: String {
            value(after: argument) == "direct" ? "host" : "relay"
        }

        /// Whether the scripted camera authorizer grants access (`-msgr-ui-test-camera denied` refuses it).
        static var cameraGranted: Bool {
            value(after: cameraArgument) != "denied"
        }

        private static func value(after flag: String) -> String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
                return nil
            }
            return arguments[index + 1]
        }

        /// MSGR-8.8-IOS: the fixture coordinator's call history, recorded into the launch's throwaway database like
        /// the production stack's, so a UI test that places and ends a call sees it on the Calls tab.
        @MainActor static var history: CallHistoryRecorder?

        /// MSGR-8.6-IOS: the fixture's coordinator, so the probe's scripted remote hangup reaches the SAME one.
        @MainActor static var coordinator: CallCoordinator?

        /// MSGR-8.6-IOS: how many peer connections the coordinator asked the scripted factory for in this launch —
        /// the production seam every call's media goes through — shown by `UITestCallProbeView`.
        @MainActor static var peerConnectionsMade = 0

        /// MSGR-8.6-IOS: the PEER hangs up the active call. The step enters through the coordinator's production
        /// receive entry (`CallEnvelopeHandling.receive`, what `EnvelopeProcessor` calls for a decrypted `call`
        /// envelope) from the call's own peer and callId — never by editing the presentation.
        @MainActor
        static func remoteHangup() {
            guard let coordinator else { return }
            Task {
                guard let session = await coordinator.activeSession,
                      let hangup = CallContent(callId: session.callId, type: .hangup, video: session.video)
                else { return }
                await coordinator.receive(IncomingCallSignal(
                    sourceAci: session.peerAci,
                    sourceDeviceId: 1,
                    serverTimestamp: Int64(Date().timeIntervalSince1970 * 1000),
                    content: hangup
                ))
            }
        }

        @MainActor
        static func makePresentation(database: LaunchDatabase) -> CallPresentation {
            let candidateType = candidateType
            let recording = CallHistoryRecorder.make(store: { try MessageStore(database: database.database()) })
            history = recording.recorder
            let coordinator = CallCoordinator(
                signaling: ScriptedSignaling(),
                peers: ScriptedPeerConnections(candidateType: candidateType),
                configuration: { video in
                    PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
                },
                camera: ScriptedCamera(granted: cameraGranted),
                observers: [recording.observer]
            )
            self.coordinator = coordinator
            return CallPresentation(
                coordinator: coordinator,
                resolvePeer: { conversationID in
                    try MessageStore(database: database.database()).recipientAci(conversationID: conversationID)
                },
                describePeer: { aci in
                    let summary = try? MessageStore(database: database.database()).directConversationSummary(aci: aci)
                    return CallPresentation.Peer(
                        name: summary?.title ?? "Unknown",
                        tintIndex: AvatarMonogram.tintIndex(
                            for: summary?.id ?? "",
                            count: MsgrColor.avatarTints.count
                        )
                    )
                },
                // The launch database holds no profile name, so the own tile keeps its "Y" fallback.
                ownProfileName: { AppEnvironment.ownProfileName(in: database) }
            )
        }
    }

    /// Sends nothing; every peer may be called.
    private struct ScriptedSignaling: CallSignaling {
        func sendCall(_: CallContent, to _: String) async throws(MessageSendFailure) {}

        func allowsCall(with _: String) async -> Bool {
            true
        }
    }

    /// Answers camera access as the launch scripted it; never shows the system prompt.
    private struct ScriptedCamera: CameraAuthorizing {
        let granted: Bool

        func requestCameraAccess() async -> Bool {
            granted
        }
    }

    private struct ScriptedPeerConnections: PeerConnectionFactory {
        let candidateType: String

        func makePeerConnection(
            configuration _: PeerConnectionConfiguration,
            events: AsyncStream<PeerConnectionEvent>.Continuation
        ) async throws -> any PeerConnecting {
            await MainActor.run { UITestCallFixture.peerConnectionsMade += 1 }
            return ScriptedPeerConnection(candidateType: candidateType, events: events)
        }
    }

    /// Answers its own offer: connecting, the scripted selected pair, connected. Camera steps are acknowledged with no
    /// capture device behind them.
    private struct ScriptedPeerConnection: PeerConnecting {
        let candidateType: String
        let events: AsyncStream<PeerConnectionEvent>.Continuation

        func createOffer() async throws -> String {
            events.yield(.state(.connecting))
            events.yield(.selectedCandidatePair(localType: candidateType, remoteType: candidateType))
            events.yield(.state(.connected))
            return "v=0"
        }

        func createAnswer() async throws -> String {
            "v=0"
        }

        func setRemoteDescription(_: String, isOffer _: Bool) async throws {}
        func addCandidate(_: CallContent.Candidate) async throws {}
        func setAudioEnabled(_: Bool) async {}
        /// The scripted camera always "starts": the outgoing video is live exactly while enabled.
        func setVideoEnabled(_ enabled: Bool) async -> Bool {
            enabled
        }

        func setCameraFacing(_: CameraFacing) async {}

        func close() async {
            events.finish()
        }
    }
#endif
