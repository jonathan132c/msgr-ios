/// MSGR-31.2-IOS's flash rules, pure: Auto fires only in low light, On on every photo, Off never. The rear camera hands
/// the setting to the device (`AVCapturePhotoSettings.flashMode` measures the light); the front camera has no flash,
/// so it lights the face with a full-screen white screen flash instead, and tells the device Off. (Moved out of
/// CameraModel.swift unchanged by MSGR-31.4-IOS, which adds `recordingTorch`.)
public enum CameraFlashPolicy {
    /// How long the screen flash is up before the frame is taken (one display refresh plus the panel's rise; no
    /// design value exists for it).
    public static let screenFlashLead: Duration = .milliseconds(150)

    /// Whether a photo with `flash` fires, given the scene's light.
    public static func fires(_ flash: CameraFlash, lowLight: Bool) -> Bool {
        switch flash {
        case .auto: lowLight
        case .on: true
        case .off: false
        }
    }

    /// Whether the full-screen white screen flash shows for this photo: only on the front camera, by `fires`.
    public static func usesScreenFlash(flash: CameraFlash, position: CameraPosition, lowLight: Bool) -> Bool {
        position == .front && fires(flash, lowLight: lowLight)
    }

    /// The flash the capture device is asked for: the setting on the rear camera, Off on the front.
    public static func deviceFlash(_ flash: CameraFlash, position: CameraPosition) -> CameraFlash {
        position == .front ? .off : flash
    }

    /// Whether a clip lights the torch (MSGR-31.4-IOS): Flash On only. The capture device lights it on the rear
    /// camera alone (the front camera has none), also after a flip mid-clip.
    public static func recordingTorch(_ flash: CameraFlash) -> Bool {
        flash == .on
    }
}
