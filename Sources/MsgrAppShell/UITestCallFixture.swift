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
    /// relay|direct` names (relay by default). No network, no TURN fetch, no WebRTC. Never built in Release.
    enum UITestCallFixture {
        static let argument = "-msgr-ui-test-call"

        /// Whether the launch asked for the call fixture's pair type (any UI-test launch gets the fixture's calls).
        static var isRequested: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains(argument)
        }

        /// The ICE candidate type the scripted connection's selected pair reports: `relay` or `host`.
        static var candidateType: String {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return "relay"
            }
            return arguments[index + 1] == "direct" ? "host" : "relay"
        }

        @MainActor
        static func makePresentation(database: LaunchDatabase) -> CallPresentation {
            let candidateType = candidateType
            let coordinator = CallCoordinator(
                signaling: ScriptedSignaling(),
                peers: ScriptedPeerConnections(candidateType: candidateType),
                configuration: { video in
                    PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
                }
            )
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
                }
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

    private struct ScriptedPeerConnections: PeerConnectionFactory {
        let candidateType: String

        func makePeerConnection(
            configuration _: PeerConnectionConfiguration,
            events: AsyncStream<PeerConnectionEvent>.Continuation
        ) async throws -> any PeerConnecting {
            ScriptedPeerConnection(candidateType: candidateType, events: events)
        }
    }

    /// Answers its own offer: connecting, the scripted selected pair, connected.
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

        func close() async {
            events.finish()
        }
    }
#endif
