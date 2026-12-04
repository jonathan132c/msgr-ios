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

    /// The idle status line under the top row (announced as it changes; MSGR-31.4-IOS adds recording).
    public static let idleStatus = "Nothing is saved until you send"

    /// The status line's text: the failure while a capture failure shows, the idle line otherwise.
    public static func status(captureFailed: Bool) -> String {
        captureFailed ? Self.captureFailed : idleStatus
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
    /// The shutter's label in Photo mode (MSGR-31.4-IOS adds Start / Stop recording).
    public static let shutterLabel = "Take photo"
    /// Flip's label: the camera a tap switches to.
    public static func flipLabel(position: CameraPosition) -> String {
        position == .back ? "Switch to front camera" : "Switch to rear camera"
    }

    /// The hint under the shutter in Photo mode.
    public static let photoHint = "Tap for a photo, hold for video"
    /// Shown above the shutter when a capture failed; the camera stays open.
    public static let captureFailed = "Couldn't take the photo. Try again."

    // MARK: QR chip (MSGR-31.12-IOS)

    /// A desktop link code's chip.
    public static let qrLinkDesktop = "Link this desktop"
    /// A safety number code's chip.
    public static let qrVerifySafetyNumber = "Verify safety number"
    /// The `.text` chip's one action.
    public static let qrCopy = "Copy"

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
    public static let reviewBackLabel = "Back"
    public static let reviewCloseLabel = "Close camera"
}
