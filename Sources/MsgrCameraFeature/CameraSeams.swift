import CoreGraphics
import Foundation

/// The two capture modes of the Photo / Video switch (MSGR-31.2-IOS): Photo takes a photo on a tap (and records while
/// the shutter is held), Video records from one tap to the next (MSGR-31.4-IOS, `CameraModel.availableModes`).
public enum CameraMode: String, CaseIterable, Sendable {
    case photo
    case video
}

/// The flash setting Flash cycles through, Auto → On → Off → Auto, persisted per device (`CameraSettings`).
public enum CameraFlash: String, CaseIterable, Sendable {
    /// Fires only in low light.
    case auto
    /// Fires on every photo.
    case on
    /// Never fires.
    case off

    /// The next setting a Flash tap selects.
    public var next: CameraFlash {
        switch self {
        case .auto: .on
        case .on: .off
        case .off: .auto
        }
    }
}

/// Which camera the session runs: the rear camera at open, the front one after Flip.
public enum CameraPosition: String, Sendable {
    case back
    case front
}

/// A physical lens the device has, as `AVCaptureDevice.DiscoverySession` reports it (`CameraCapturing.lenses`).
public enum CameraLens: String, CaseIterable, Sendable {
    case ultraWide
    case wide
    case telephoto
}

/// What the session is asked to run: AC1's "rear lens at 1× in Photo mode" is `CameraConfiguration.opening`.
public struct CameraConfiguration: Equatable, Sendable {
    public var position: CameraPosition
    /// The zoom in the pills' terms: 1 is the wide lens, 0.5 the ultra-wide, 2 the telephoto.
    public var zoomFactor: Double
    public var mode: CameraMode

    public init(position: CameraPosition, zoomFactor: Double, mode: CameraMode) {
        self.position = position
        self.zoomFactor = zoomFactor
        self.mode = mode
    }

    /// The session the camera opens on: rear, 1×, Photo.
    public static let opening = CameraConfiguration(position: .back, zoomFactor: 1, mode: .photo)
}

/// Camera access as the system reports it. Restricted counts as denied: both show the in-screen message.
public enum CameraPermission: Sendable {
    case notDetermined
    case authorized
    case denied
}

/// The capture device seam (MSGR-31.2-IOS): `LiveCameraCapture` over ONE `AVCaptureSession` on iOS, a scripted fixture
/// in DEBUG UI tests and a recording fake in XCTest. It never keeps, logs or saves a frame: a photo comes back as
/// bytes, and `CameraCaptureStore` is the only place they are written.
public protocol CameraCapturing: Sendable {
    /// The lenses the device has at `position` (the zoom pills show only these).
    func lenses(at position: CameraPosition) async -> [CameraLens]
    /// Configures (or reconfigures) the one session and starts it running.
    func configure(_ configuration: CameraConfiguration) async throws
    /// Moves the zoom smoothly to `factor` (a pill tap or a pinch), in the pills' terms.
    func setZoom(_ factor: Double) async
    /// Sets focus and exposure at `point` (0…1 in the viewfinder, top-left origin); `locked` holds them there until
    /// the next tap.
    func focus(at point: CGPoint, locked: Bool) async
    /// Whether the scene is dark enough that Auto fires (the front camera's screen flash asks this).
    func isLowLight() async -> Bool
    /// Takes one photo with the rear flash set to `flash` (Auto / On / Off as `AVCapturePhotoSettings.flashMode`).
    func capturePhoto(flash: CameraFlash) async throws -> Data
    /// Starts recording ONE clip into `url` (a file `CameraCaptureStore.reserveMovie()` named) with `settings`
    /// (MSGR-31.4-IOS). `torch` lights the rear camera's torch while it records; `audio` false adds no audio track at
    /// all (microphone access refused). A flip while recording is a `configure` that keeps writing the same file.
    func startRecording(to url: URL, settings: CameraRecordingSettings, torch: Bool, audio: Bool) async throws
    /// Finishes the clip and returns its file: the one continuous file `startRecording` began, whatever was flipped.
    func stopRecording() async throws -> URL
    /// Updates the torch of the clip recording now (Flash changed mid-clip); a no-op when nothing records.
    func setRecordingTorch(_ on: Bool) async
    /// Stops the session.
    func stop() async
    /// MSGR-31.12-IOS: the text of every QR code the running session decodes on the device (QR only, no separate
    /// mode — CameraSeams+QR.swift). Each call starts a fresh stream and finishes the one before (the model takes one
    /// per open and stops reading it on close). Only the decoded text leaves the device seam, never a frame.
    func qrCodes() -> AsyncStream<String>
}

/// Microphone permission (MSGR-31.4-IOS): asked only when the first video starts, never at open; a refusal records
/// silently. Restricted counts as denied.
public protocol MicrophoneAuthorizing: Sendable {
    func status() -> CameraPermission
    /// Shows the system prompt (the project's `NSMicrophoneUsageDescription`) and returns whether access was granted.
    func request() async -> Bool
}

/// No microphone: every clip records without sound (the default where none is wired, and macOS).
public struct NoMicrophone: MicrophoneAuthorizing {
    public init() {}

    public func status() -> CameraPermission {
        .denied
    }

    public func request() async -> Bool {
        false
    }
}

/// Why a capture device could not run, take a photo or record (no camera, no image in the result, or no clip file).
public enum CameraCaptureError: Error, Equatable, Sendable {
    case unavailable
    case noImage
    case noClip
}

/// Camera permission (MSGR-31.2-IOS): asked the first time the camera opens, never again once answered.
public protocol CameraAuthorizing: Sendable {
    func status() -> CameraPermission
    /// Shows the system prompt (the project's one-line `NSCameraUsageDescription`) and returns whether access was
    /// granted.
    func request() async -> Bool
}

/// The flash and grid choices, kept per device in local settings (never the database, sync or a backup).
public struct CameraSettings: Equatable, Sendable {
    public var flash: CameraFlash
    public var showsGrid: Bool

    public init(flash: CameraFlash = .auto, showsGrid: Bool = false) {
        self.flash = flash
        self.showsGrid = showsGrid
    }

    /// Nothing saved: Auto, grid off.
    public static let defaults = CameraSettings()
}

/// Where the shell keeps `CameraSettings` (standard defaults in production, a file in the pinned store directory in a
/// DEBUG UI-test launch so a relaunch reads them back).
public protocol CameraSettingsStoring: Sendable {
    func read() -> CameraSettings
    func write(_ settings: CameraSettings)
}
