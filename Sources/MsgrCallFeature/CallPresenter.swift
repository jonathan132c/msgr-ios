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
