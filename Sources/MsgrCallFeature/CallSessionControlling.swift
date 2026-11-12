import Foundation
import MsgrCore
import SwiftUI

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
    /// Turns the outgoing camera on or off (MSGR-8.4-IOS; a video call only). The coordinator answers with a
    /// `.camera` update — `.on` only once the video track is enabled with access granted.
    func setCameraEnabled(_ enabled: Bool) async
    /// Switches between the front and back camera (MSGR-8.4-IOS; a video call only).
    func flipCamera() async
}

/// One state change the shell forwards from the coordinator's `callId`-scoped events to the screen.
public enum CallScreenUpdate: Equatable, Sendable {
    case phase(CallPhase)
    case transport(CallTransportState)
    case muted(Bool)
    /// Actual outgoing progress audio, forwarded by the shell from the native player.
    case ringback(Bool)
    /// MSGR-8.4-IOS: the outgoing camera is on, off or denied.
    case camera(CallCameraState)
    /// MSGR-8.4-IOS: the capture camera changed (Flip camera).
    case facing(CameraFacing)
    case ended
}

/// Which video a call screen tile shows (MSGR-8.4-IOS).
public enum CallVideoFeed: Equatable, Hashable, Sendable {
    /// The peer's incoming video (the remote tile).
    case remote
    /// This device's camera preview (the self-view).
    case local
}

/// The video renderers a video call draws (MSGR-8.4-IOS): an opaque view per feed, handed in by the app target from the
/// iOS-only MsgrCalls media stack (an `RTCMTLVideoView` there), so this module never links WebRTC. Without one —
/// `swift test`, previews, a UI-test launch — the tiles draw their initials only.
public struct CallVideoSurface: Sendable {
    private let make: @MainActor @Sendable (CallVideoFeed) -> AnyView

    public init(make: @escaping @MainActor @Sendable (CallVideoFeed) -> AnyView) {
        self.make = make
    }

    @MainActor
    func view(for feed: CallVideoFeed) -> AnyView {
        make(feed)
    }
}
