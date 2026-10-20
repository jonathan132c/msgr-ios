/// Where one 1:1 call is (MSGR-8.3-IOS). Shared by MsgrProtocol's `CallCoordinator`, which drives it, and the call
/// screen, which only displays it, so neither module needs the other.
public enum CallPhase: String, Equatable, Sendable {
    /// This device sent an offer and waits for the answer.
    case outgoingRinging
    /// A fresh offer arrived and waits for the user to accept or decline it.
    case incomingRinging
    /// Offer and answer are exchanged; ICE is still connecting.
    case connecting
    /// Media flows.
    case connected
    /// The call is over (either side hung up, the peer was busy, or it failed). Terminal.
    case ended
}

/// Who started a call.
public enum CallDirection: String, Equatable, Sendable {
    case outgoing
    case incoming
}

/// Why a call ended; the reason travels in a `hangup` content as `reason` only when it is not `.hangup`.
public enum CallEndReason: String, Equatable, Sendable {
    /// Either side pressed End (or declined).
    case hangup
    /// The peer answered the offer with `busy`.
    case busy
    /// The peer connection failed or could not be created.
    case failed
    /// Nobody answered in time.
    case timeout
}

/// How the media of a call reaches the peer, as the screen states it (MSGR-8.3-IOS). Derived ONLY from the peer
/// connection's selected candidate pair — never from the Always relay calls preference — so the line can never claim
/// "relayed" for a call that went direct (or the reverse).
public enum CallTransportState: Equatable, Sendable {
    /// No candidate pair is selected yet.
    case unknown
    /// The selected pair's local or remote candidate is a TURN relay candidate: neither side sees the other's IP.
    case relayed
    /// The selected pair is host / server-reflexive / peer-reflexive on both ends.
    case direct

    /// The pair's ICE candidate types (`host`, `srflx`, `prflx`, `relay`) decide the state: relayed when either end
    /// is `relay`, direct otherwise.
    public init(localCandidateType: String, remoteCandidateType: String) {
        let relay = "relay"
        self = localCandidateType.lowercased() == relay || remoteCandidateType.lowercased() == relay
            ? .relayed
            : .direct
    }

    /// The header line under the peer name: "Encrypted · relayed", "Encrypted · direct", or "Encrypted" while no pair
    /// is selected.
    public var statusText: String {
        switch self {
        case .unknown: "Encrypted"
        case .relayed: "Encrypted · relayed"
        case .direct: "Encrypted · direct"
        }
    }
}

/// Which camera a video call captures from (MSGR-8.4-IOS). Flip camera switches between the two; a call starts on the
/// front camera.
public enum CameraFacing: String, Equatable, Hashable, Sendable {
    case front
    case back

    /// The other camera.
    public var flipped: CameraFacing {
        self == .front ? .back : .front
    }
}

/// What this device's camera is doing in a call (MSGR-8.4-IOS), as the coordinator reports it and the call screen
/// shows it. Distinguishes a user turning the camera off from the camera being unavailable because access was denied,
/// so a denied permission can never read as an active camera.
public enum CallCameraState: String, Equatable, Hashable, Sendable {
    /// No outgoing video: a voice call, or the user turned the camera off.
    case off
    /// Camera access is denied: no outgoing video, and turning the camera on asks again instead of claiming it is on.
    case denied
    /// The outgoing video track is enabled and the capturer is running.
    case on

    /// Whether the outgoing video track is live. True ONLY for `.on`.
    public var isActive: Bool {
        self == .on
    }
}

/// The running call duration as the call screen shows it: `m:ss` below an hour, `h:mm:ss` from an hour on. Negative
/// input reads as zero.
public enum CallDurationFormatter {
    public static func string(seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours):\(twoDigits(minutes)):\(twoDigits(secs))"
        }
        return "\(minutes):\(twoDigits(secs))"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
