import Foundation
import MsgrCore
import Observation

/// The state of one call on screen (MSGR-8.3-IOS), driven ONLY by the coordinator's `callId`-scoped events (forwarded
/// by the shell as `CallScreenUpdate`s) and acting only through `CallSessionControlling`. macOS-buildable, so
/// `CallModelTests` drives it with a recording fake and a manual clock.
///
/// Invariants: it holds the peer's display name, never an aci; the relayed / direct line is whatever the selected
/// candidate pair said (`transport`), never inferred from a preference; the duration counts from the moment the call
/// connected, on the injected clock; the camera (MSGR-8.4-IOS) reads `.on` only after the coordinator said so, so a
/// pending or denied permission never shows an active camera.
@MainActor
@Observable
public final class CallModel: Identifiable {
    /// The call id (opaque; correlates the screen with the coordinator's events).
    public let id: String
    public let peerName: String
    public let initials: String
    public let tintIndex: Int
    public let direction: CallDirection
    /// MSGR-8.4-IOS: whether this is a video call (camera and Flip controls, the remote video tile and self-view).
    public let isVideo: Bool
    /// The renderers of a video call's tiles; nil draws initials only.
    public let videoSurface: CallVideoSurface?
    public private(set) var phase: CallPhase
    public private(set) var transport: CallTransportState = .unknown
    public private(set) var isMuted = false
    /// True only while the media stack reports the repeating outgoing progress tone playing.
    public private(set) var isRingbackPlaying = false
    /// The outgoing camera as the coordinator last reported it. Starts `.off` and becomes `.on` ONLY on the
    /// coordinator's word, so a pending or denied permission never shows an active camera.
    public private(set) var camera: CallCameraState = .off
    public private(set) var facing: CameraFacing = .front
    public private(set) var connectedAt: Date?

    @ObservationIgnored private let controls: any CallSessionControlling
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(
        callId: String,
        peerName: String,
        tintIndex: Int,
        direction: CallDirection,
        isVideo: Bool = false,
        videoSurface: CallVideoSurface? = nil,
        controls: any CallSessionControlling,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        id = callId
        self.peerName = peerName
        initials = AvatarMonogram.initials(for: peerName)
        self.tintIndex = tintIndex
        self.direction = direction
        self.isVideo = isVideo
        self.videoSurface = isVideo ? videoSurface : nil
        phase = direction == .outgoing ? .outgoingRinging : .incomingRinging
        self.controls = controls
        self.now = now
    }

    // MARK: - Events

    /// Applies one forwarded coordinator event.
    public func apply(_ update: CallScreenUpdate) {
        switch update {
        case let .phase(next):
            applyPhase(next)
        case let .transport(state):
            transport = state
        case let .muted(muted):
            isMuted = muted
        case let .ringback(playing):
            guard phase != .ended, phase != .connected, direction == .outgoing else { return }
            isRingbackPlaying = playing
        case let .camera(state):
            guard isVideo else { return }
            camera = state
        case let .facing(next):
            guard isVideo else { return }
            facing = next
        case .ended:
            isRingbackPlaying = false
            phase = .ended
        }
    }

    private func applyPhase(_ next: CallPhase) {
        guard phase != .ended else { return }
        phase = next
        if next == .connected || next == .ended {
            isRingbackPlaying = false
        }
        if next == .connected, connectedAt == nil {
            connectedAt = now()
        }
    }

    // MARK: - Actions

    /// Mute / unmute the outgoing audio track.
    public func toggleMute() async {
        guard phase != .ended else { return }
        let target = !isMuted
        isMuted = target
        await controls.setMuted(target)
    }

    /// Turn camera on / off (MSGR-8.4-IOS). Turning it off shows off at once; turning it on waits for the
    /// coordinator's `.camera(.on)` — never claimed before the track is live, and never while access is denied.
    public func toggleCamera() async {
        guard canControlCamera else { return }
        let target = !camera.isActive
        if !target {
            camera = .off
        }
        await controls.setCameraEnabled(target)
    }

    /// Flip camera (MSGR-8.4-IOS); the new facing arrives as a `.facing` update once the capturer switched.
    public func flipCamera() async {
        guard canControlCamera else { return }
        await controls.flipCamera()
    }

    /// End (or decline) the call.
    public func end() async {
        await controls.end()
        isRingbackPlaying = false
        phase = .ended
    }

    /// Accept the ringing incoming call.
    public func accept() async {
        guard phase == .incomingRinging else { return }
        await controls.accept()
    }

    // MARK: - Derived

    /// "Encrypted · relayed" / "Encrypted · direct" / "Encrypted".
    public var statusText: String {
        transport.statusText
    }

    /// Whether Accept is offered (an incoming call still ringing).
    public var canAccept: Bool {
        phase == .incomingRinging
    }

    /// The state line at `date`: the phase, or the running duration once connected.
    public func stateText(at date: Date) -> String {
        Self.stateText(phase: phase, connectedAt: connectedAt, isVideo: isVideo, at: date)
    }

    /// The state line from values alone, for a timeline evaluated off the main actor (`ActiveCallBanner`).
    public nonisolated static func stateText(
        phase: CallPhase, connectedAt: Date?, isVideo: Bool, at date: Date
    ) -> String {
        let elapsed = connectedAt.map { Int(date.timeIntervalSince($0).rounded(.down)) }
        return CallPresenter.stateText(phase: phase, elapsedSeconds: elapsed, isVideo: isVideo)
    }

    /// The state line now.
    public var stateText: String {
        stateText(at: now())
    }

    /// The self tile's caption: "Camera off" (" · muted") unless the camera is on.
    public var selfCaption: String {
        CallPresenter.selfCaption(isMuted: isMuted, cameraActive: camera.isActive)
    }

    /// Whether the camera and Flip controls act: a video call that is not ringing in and not over.
    public var canControlCamera: Bool {
        isVideo && phase != .ended && phase != .incomingRinging
    }

    /// Whether the self-view shows the live camera preview (only while the camera is on).
    public var showsLocalVideo: Bool {
        isVideo && camera.isActive
    }
}
