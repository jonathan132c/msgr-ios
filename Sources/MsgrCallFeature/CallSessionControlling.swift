import Foundation
import MsgrCore

/// What the call screen asks of the call it shows (MSGR-8.3-IOS). The app shell fills it with MsgrProtocol's
/// `CallCoordinator`, scoped to one `callId`; this module never links MsgrProtocol, MsgrAPI or WebRTC, so the screen
/// itself cannot reach the network, a key, an SDP or a candidate.
public protocol CallSessionControlling: Sendable {
    /// Mutes (or unmutes) the outgoing audio track.
    func setMuted(_ muted: Bool) async
    /// Ends the call (or declines a ringing one) and tells the peer.
    func end() async
    /// Accepts the ringing incoming call.
    func accept() async
}

/// One state change the shell forwards from the coordinator's `callId`-scoped events to the screen.
public enum CallScreenUpdate: Equatable, Sendable {
    case phase(CallPhase)
    case transport(CallTransportState)
    case muted(Bool)
    case ended
}
