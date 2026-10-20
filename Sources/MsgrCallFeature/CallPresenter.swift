import Foundation
import MsgrCore

/// The call screen's copy (MSGR-8.3-IOS), pure so `CallPresenterTests` pins every string.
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

    /// The line under the status: the phase, or the running duration once connected.
    public static func stateText(phase: CallPhase, elapsedSeconds: Int?) -> String {
        switch phase {
        case .outgoingRinging:
            "Calling…"
        case .incomingRinging:
            "Incoming voice call"
        case .connecting:
            "Connecting…"
        case .connected:
            CallDurationFormatter.string(seconds: elapsedSeconds ?? 0)
        case .ended:
            "Call ended"
        }
    }

    /// The self tile's caption: "Camera off", with " · muted" while muted (the artboard's "Jonas · muted").
    public static func selfCaption(isMuted: Bool) -> String {
        isMuted ? cameraOff + mutedSuffix : cameraOff
    }
}
