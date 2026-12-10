/// Every string the camera screen and its review placeholder show or speak (MSGR-31.2-IOS, design/msgr/Camera.dc.html
/// and the ticket's accessibility list). Pure, so CameraPresenterTests pins each one.
public enum CameraPresenter {
    // MARK: Top row

    public static let closeLabel = "Close camera"
    /// The word beside the flash glyph (`flashWord`: Auto / On / Off).
    public static func flashWord(_ flash: CameraFlash) -> String {
        switch flash {
        case .auto: "Auto"
        case .on: "On"
        case .off: "Off"
        }
    }

    /// Flash's label, "Flash Auto" (the ticket's "Flash Auto (tap to change)": the label plus `flashHint`).
    public static func flashLabel(_ flash: CameraFlash) -> String {
        "Flash \(flashWord(flash))"
    }

    /// Flash's accessibility hint: the "(tap to change)" of the ticket's label list.
    public static let flashHint = "Tap to change"

    /// Grid's label: what a tap does ("Show grid" while off, "Hide grid" while on).
    public static func gridLabel(showsGrid: Bool) -> String {
        showsGrid ? "Hide grid" : "Show grid"
    }

    // MARK: Viewfinder

    /// The focus square, as VoiceOver names it. The rule-of-thirds overlay is decorative and hidden from VoiceOver; the
    /// Grid toggle carries its name and selected state (MSGR-11.216-IOS).
    public static let focusLabel = "Focus"

    // MARK: Status line

    /// The idle status line under the top row (announced as it changes; while recording it is the timer instead).
    public static let idleStatus = "Nothing is saved until you send"

    /// The status line's text: the failure while a capture failure shows (`recordFailed` after a clip), the idle line
    /// otherwise.
    public static func status(captureFailed: Bool, video: Bool = false) -> String {
        guard captureFailed else { return idleStatus }
        return video ? recordFailed : Self.captureFailed
    }

    // MARK: Recording (MSGR-31.4-IOS)

    /// The status line's timer while recording, elapsed / limit in minutes and seconds: "00:07 / 01:00".
    public static func timerText(elapsed: Int, limit: Int = CameraRecording.limitSeconds) -> String {
        "\(clock(elapsed)) / \(clock(limit))"
    }

    /// Shown in the status line, after the timer, while a clip records without microphone access.
    public static let withoutSound = "Recording without sound"

    /// What the live region announces as recording starts.
    public static let recordingStarted = "Recording started"
    /// What it announces as recording stops (a tap, a release, the limit or an interruption).
    public static let recordingStopped = "Recording stopped"
    static let preparingVideo = "Preparing video…"
    static let loadingVideo = "Loading video…"
    /// What it announces at `CameraRecording.warningSeconds` (00:50).
    public static let tenSecondsLeft = "10 seconds left"

    /// What the live region announces when the recording clock reaches `elapsed`: "10 seconds left" at 00:50, nothing
    /// otherwise (the timer itself is never read out every second).
    public static func recordingAnnouncement(elapsed: Int) -> String? {
        elapsed == CameraRecording.warningSeconds ? tenSecondsLeft : nil
    }

    private static func clock(_ seconds: Int) -> String {
        let clamped = max(seconds, 0)
        let minutes = clamped / 60
        let rest = clamped % 60
        return (minutes < 10 ? "0" : "") + "\(minutes):" + (rest < 10 ? "0" : "") + "\(rest)"
    }

    /// Whether the privacy lock is drawn beside the status text: only beside the idle "Nothing is saved" line, never
    /// beside an error (MSGR-11.216-IOS).
    public static func showsPrivacyLock(captureFailed: Bool) -> Bool {
        !captureFailed
    }

    /// What VoiceOver is told when the status line's text goes from `previous` to `current`: the new text, or nil when
    /// nothing changed (the line's stand-in for a `role="status"` live region, MSGR-11.216-IOS).
    public static func statusAnnouncement(from previous: String, to current: String) -> String? {
        previous == current ? nil : current
    }

    // MARK: Control area

    public static func modeTitle(_ mode: CameraMode) -> String {
        switch mode {
        case .photo: "Photo"
        case .video: "Video"
        }
    }

    public static let pickerLabel = "Choose from your photos"
    /// The shutter's label in Photo mode.
    public static let shutterLabel = "Take photo"

    /// The shutter's label (MSGR-31.4-IOS): Take photo in Photo mode, Start / Stop recording in Video mode — and Stop
    /// recording whenever a clip is recording (a hold in Photo mode, or after switching modes mid-clip).
    public static func shutterLabel(mode: CameraMode, recording: Bool) -> String {
        if recording {
            return "Stop recording"
        }
        return mode == .video ? "Start recording" : shutterLabel
    }

    /// Flip's label: the camera a tap switches to.
    public static func flipLabel(position: CameraPosition) -> String {
        position == .back ? "Switch to front camera" : "Switch to rear camera"
    }

    /// The hint under the shutter in Photo mode.
    public static let photoHint = "Tap for a photo, hold for video"

    /// The hint under the shutter: Photo's, or Video's "Tap to record" idle and "Tap to stop. Up to 1 minute." while a
    /// clip records (MSGR-31.4-IOS) — "Release to stop. Up to 1 minute." while Photo mode's hold (`held`) records,
    /// which stops on release, not on a tap.
    public static func hint(mode: CameraMode, recording: Bool, held: Bool = false) -> String {
        if recording {
            return held ? "Release to stop. Up to 1 minute." : "Tap to stop. Up to 1 minute."
        }
        return mode == .video ? "Tap to record" : photoHint
    }

    /// Shown above the shutter when a capture failed; the camera stays open.
    public static let captureFailed = "Couldn't take the photo. Try again."
    /// Shown when a clip could not be recorded or kept (MSGR-31.4-IOS).
    public static let recordFailed = "Couldn't record the video. Try again."

    // MARK: QR chip (MSGR-31.12-IOS)

    /// A desktop link code's chip.
    public static let qrLinkDesktop = "Link this desktop"
    /// A safety number code's chip.
    public static let qrVerifySafetyNumber = "Verify safety number"
    /// The `.text` chip's one action.
    public static let qrCopy = "Copy"
    /// The chip's accessibility value while its tap is still being answered (MSGR-11.218-IOS).
    public static let qrOpening = "Opening"

    /// A username link's chip: "Add Mara Okafor".
    public static func qrAdd(_ name: String) -> String {
        "Add \(name)"
    }

    /// A group invite link's chip: "Join Tenants Union".
    public static func qrJoin(_ group: String) -> String {
        "Join \(group)"
    }

    /// What VoiceOver is told when a chip appears: "QR code found: Link this desktop".
    public static func qrAnnouncement(_ chip: CameraQRChip) -> String {
        "QR code found: \(chip.label)"
    }

    // MARK: Permission

    /// The in-screen message while camera access is denied or restricted — never a black viewfinder.
    public static let deniedTitle = "Camera access is off"
    public static let deniedMessage = "Allow camera access in Settings to take photos in msgr."
    public static let openSettings = "Open Settings"

    // MARK: Review placeholder (MSGR-31.6-IOS replaces it)

    public static let reviewImageLabel = "Captured photo"
    /// The recorded clip's row on the placeholder review, and its length ("Recorded video", "00:03").
    public static let reviewVideoLabel = "Recorded video"
    public static func reviewVideoValue(seconds: Int) -> String {
        clock(seconds)
    }

    public static let reviewBackLabel = "Back"
    public static let reviewCloseLabel = "Close camera"
}
