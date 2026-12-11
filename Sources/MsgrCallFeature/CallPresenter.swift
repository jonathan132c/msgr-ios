import Foundation
import MsgrCore

/// The call screen's copy (MSGR-8.3-IOS; MSGR-8.4-IOS adds the video controls, MSGR-8.6-IOS Minimize and the
/// active-call banner), pure so `CallStyleTests` pins every string.
public enum CallPresenter {
    public static let muteLabel = "Mute microphone"
    public static let unmuteLabel = "Unmute microphone"
    public static let endLabel = "End"
    public static let declineLabel = "Decline"
    public static let acceptLabel = "Accept"
    public static let cameraOff = "Camera off"
    public static let you = "You"
    public static let mutedSuffix = " · muted"
    /// The accessibility value of the Mute button: what the audio track is doing.
    public static let microphoneOn = "Microphone on"
    public static let microphoneOff = "Microphone off"
    /// MSGR-8.4-IOS: the camera control (the artboard's "Turn camera on").
    public static let cameraOnLabel = "Turn camera on"
    public static let cameraOffLabel = "Turn camera off"
    public static let flipLabel = "Flip camera"
    /// The accessibility value of the camera control: what the outgoing video is doing.
    public static let cameraActiveValue = "Camera on"
    public static let cameraDeniedValue = "Camera access denied"
    /// The accessibility value of Flip camera.
    public static let frontCamera = "Front camera"
    public static let backCamera = "Back camera"
    /// The self-view's VoiceOver action: moves it to the opposite corner (MSGR-11.42-IOS: copy lives here, not in
    /// the view).
    public static let moveSelfViewLabel = "Move self-view"
    /// MSGR-8.6-IOS: the artboard's header control (`aria-label="Minimize call"`) and the green banner's hint.
    public static let minimizeLabel = "Minimize call"
    public static let returnToCallHint = "Return to call"

    /// MSGR-11.46-IOS: the green banner's VoiceOver label, which says it is an active call before naming the peer —
    /// the peer's name alone read like a contact, not a call to return to. The state stays the banner's value.
    public static func bannerLabel(peerName: String) -> String {
        "Active call with " + peerName
    }

    // MARK: Regular width (MSGR-32.9-IOS, design/msgr/iPadCall.dc.html)

    /// The header's leading control: it minimizes the call into the return-to-call bar (the compact Minimize call).
    public static let backToChatLabel = "Back to chat"
    /// The floating bar's accessibility label.
    public static let callControlsLabel = "Call controls"
    /// The artboard's "Leave call", and the Mute / Unmute pair (the compact bar says "Mute microphone").
    public static let leaveCallLabel = "Leave call"
    public static let regularMuteLabel = "Mute"
    public static let regularUnmuteLabel = "Unmute"
    public static let moreOptionsLabel = "More call options"
    /// The own tile's muted glyph label, and its initials for an account with no profile name (the artboard's own "Y"
    /// tile); with a name the tile draws that name's initials (`ownInitials`, MSGR-11.249-IOS).
    public static let mutedLabel = "Muted"
    public static let selfInitials = "Y"

    /// The own tile's initials: the monogram of the account's profile name, or `selfInitials` when there is none (nil,
    /// blank or a name with no letters to draw). This module has no profile; the shell hands the name in.
    public static func ownInitials(profileName: String?) -> String {
        let initials = AvatarMonogram.initials(for: profileName ?? "")
        return initials.isEmpty ? selfInitials : initials
    }

    /// The header status's fixed lead: "End-to-end encrypted · <duration>".
    public static let encryptedPrefix = "End-to-end encrypted"
    public static let statusSeparator = " · "

    /// The header status line: the encryption lead, then the call state.
    public static func regularStatus(state: String) -> String {
        encryptedPrefix + statusSeparator + state
    }

    public static func regularStatusText(phase: CallPhase, elapsedSeconds: Int?, isVideo: Bool = false) -> String {
        regularStatus(state: stateText(phase: phase, elapsedSeconds: elapsedSeconds, isVideo: isVideo))
    }

    /// The line under the status: the phase, or the running duration once connected.
    public static func stateText(phase: CallPhase, elapsedSeconds: Int?, isVideo: Bool = false) -> String {
        switch phase {
        case .outgoingRinging:
            "Calling…"
        case .incomingRinging:
            isVideo ? "Incoming video call" : "Incoming voice call"
        case .connecting:
            "Connecting…"
        case .connected:
            CallDurationFormatter.string(seconds: elapsedSeconds ?? 0)
        case .ended:
            "Call ended"
        }
    }

    /// The self tile's caption: "Camera off", with " · muted" while muted (the artboard's "Jonas · muted"); while the
    /// camera is on, "You" (" · muted").
    public static func selfCaption(isMuted: Bool, cameraActive: Bool = false) -> String {
        let base = cameraActive ? you : cameraOff
        return isMuted ? base + mutedSuffix : base
    }

    /// The camera control's label: what a tap does.
    public static func cameraLabel(_ camera: CallCameraState) -> String {
        camera.isActive ? cameraOffLabel : cameraOnLabel
    }

    /// The camera control's accessibility value: on, off or denied.
    public static func cameraValue(_ camera: CallCameraState) -> String {
        switch camera {
        case .on: cameraActiveValue
        case .off: cameraOff
        case .denied: cameraDeniedValue
        }
    }

    /// Flip camera's accessibility value: the camera in use.
    public static func facingValue(_ facing: CameraFacing) -> String {
        facing == .front ? frontCamera : backCamera
    }
}
