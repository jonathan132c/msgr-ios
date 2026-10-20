import Foundation
import MsgrAPI
import MsgrCore

/// Which ICE candidates a peer connection may gather and use (WebRTC's `iceTransportPolicy`).
public enum IceTransportPolicy: String, Equatable, Sendable {
    /// Relay (TURN) candidates only: host and server-reflexive candidates are never gathered, so they can never be
    /// sent, and the peer never learns this device's IP. Always relay calls forces it.
    case relay
    /// Every candidate type.
    case all
}

/// One ICE server: its URIs and the TURN credentials that open them.
public struct IceServer: Equatable, Sendable, CustomStringConvertible {
    public let uris: [String]
    public let username: String
    public let credential: String

    public init(uris: [String], username: String, credential: String) {
        self.uris = uris
        self.username = username
        self.credential = credential
    }

    /// Redacts the credentials (nothing logs them, and an interpolation must not leak them either).
    public var description: String {
        "IceServer(uris: \(uris.count), <redacted>)"
    }
}

/// What a peer connection is built with (MSGR-8.3-IOS). Built ONCE per call, before the peer connection exists, so
/// `iceTransportPolicy` is in force before ICE gathering starts.
public struct PeerConnectionConfiguration: Equatable, Sendable {
    public let iceServers: [IceServer]
    public let iceTransportPolicy: IceTransportPolicy
    /// Whether the call carries video (MSGR-8.4-IOS adds the track; a voice call is audio only).
    public let video: Bool

    public init(iceServers: [IceServer], iceTransportPolicy: IceTransportPolicy, video: Bool) {
        self.iceServers = iceServers
        self.iceTransportPolicy = iceTransportPolicy
        self.video = video
    }

    /// The configuration for `turn`: every TURN URI (plain and TLS) with its credentials, and the policy Always relay
    /// calls (`alwaysRelay`, MSGR-4.8-IOS's preference) decides — `.relay` when on, `.all` otherwise.
    public static func make(turn: TurnCredentials, alwaysRelay: Bool, video: Bool) -> PeerConnectionConfiguration {
        PeerConnectionConfiguration(
            iceServers: [IceServer(uris: turn.uris, username: turn.username, credential: turn.password)],
            iceTransportPolicy: alwaysRelay ? .relay : .all,
            video: video
        )
    }
}

/// The ICE connection's coarse state, as the call cares about it.
public enum PeerConnectionState: Equatable, Sendable {
    case connecting
    case connected
    /// Connectivity was lost and could not be restored (`failed`), or the connection closed.
    case failed
}

/// What a peer connection reports back, in order, on the stream `PeerConnectionFactory.makePeerConnection` hands it.
public enum PeerConnectionEvent: Equatable, Sendable {
    /// A locally gathered candidate to trickle to the peer.
    case localCandidate(CallContent.Candidate)
    /// The candidate pair ICE selected (`RTCIceCandidatePair`'s local / remote candidate types): the ONLY source of the
    /// relayed / direct line on the call screen.
    case selectedCandidatePair(localType: String, remoteType: String)
    /// The ICE connection state changed.
    case state(PeerConnectionState)
}

/// One WebRTC peer connection, behind a protocol so `CallCoordinator` and every signaling test build and run on macOS
/// without WebRTC (MSGR-8.3-IOS). The iOS-only MsgrCalls target implements it over `RTCPeerConnection` (unified plan,
/// DTLS-SRTP — never disabled — and Opus through `RTCAudioSession`); tests use a recording fake.
///
/// Implementations never log an SDP, a candidate or a credential.
public protocol PeerConnecting: Sendable {
    /// Creates the local offer and sets it as the local description; returns its SDP.
    func createOffer() async throws -> String
    /// Creates the local answer (after the remote offer was set) and sets it as the local description; returns its SDP.
    func createAnswer() async throws -> String
    /// Sets the peer's offer (`isOffer`) or answer.
    func setRemoteDescription(_ sdp: String, isOffer: Bool) async throws
    /// Adds one candidate the peer trickled.
    func addCandidate(_ candidate: CallContent.Candidate) async throws
    /// Enables or disables the outgoing audio track (Mute).
    func setAudioEnabled(_ enabled: Bool) async
    /// Closes the connection and releases its tracks and the audio session. Idempotent.
    func close() async
}

/// Builds peer connections. `events` is the stream the connection reports on; the coordinator consumes it in order.
public protocol PeerConnectionFactory: Sendable {
    func makePeerConnection(
        configuration: PeerConnectionConfiguration,
        events: AsyncStream<PeerConnectionEvent>.Continuation
    ) async throws -> any PeerConnecting
}
