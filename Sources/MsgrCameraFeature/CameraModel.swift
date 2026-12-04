import CoreGraphics
import Foundation
import Observation

/// The camera screen's state (MSGR-31.2-IOS, design/msgr/Camera.dc.html). It opens the one session on the rear wide
/// lens at 1× in Photo mode (`CameraConfiguration.opening`), asks for camera access the first time, and acts only
/// through its seams: `CameraCapturing` for the device, `CameraAuthorizing` for permission, `CameraSettingsStoring` for
/// the per-device flash / grid choices and `CameraCaptureStore` for the one protected capture file. It never sees the
/// photo library.
///
/// A shutter tap in Photo mode captures and goes straight to review (`review`); Back discards the capture and returns
/// to the camera, and closing the sheet discards it too. Focus and exposure live in CameraModel+Focus.swift.
@MainActor
@Observable
public final class CameraModel {
    /// The modes this ticket makes live: Photo. The Video pill is drawn; MSGR-31.4-IOS adds `.video` here.
    public static let availableModes: Set<CameraMode> = [.photo]

    /// Camera access; `.denied` shows the in-screen message and attaches no viewfinder.
    public private(set) var permission: CameraPermission = .notDetermined
    public private(set) var mode: CameraMode = .photo
    public private(set) var flash: CameraFlash
    public private(set) var showsGrid: Bool
    public private(set) var position: CameraPosition = .back
    /// The zoom pills for the lenses the current camera has.
    public private(set) var pills: [CameraZoomPill] = CameraLensPills.pills(for: [.wide])
    /// The current zoom in the pills' terms (1 = the wide lens).
    public private(set) var zoomFactor: Double = 1
    /// The capture under review, or nil while the viewfinder shows.
    public private(set) var review: CameraCapture?
    /// Whether a photo is being taken (a second shutter tap is ignored meanwhile).
    public private(set) var isCapturing = false
    /// Whether the last capture failed (the camera stays open; nothing is written).
    public private(set) var captureFailed = false
    /// Whether the front camera's full-screen white screen flash is up.
    public private(set) var isScreenFlashing = false
    /// The focus square, or nil (CameraModel+Focus.swift).
    public internal(set) var focus: CameraFocus?

    @ObservationIgnored let capture: any CameraCapturing
    @ObservationIgnored private let authorization: any CameraAuthorizing
    @ObservationIgnored private let settings: (any CameraSettingsStoring)?
    @ObservationIgnored let store: CameraCaptureStore
    @ObservationIgnored let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored var focusTask: Task<Void, Never>?
    @ObservationIgnored private var pinchStart: Double?
    @ObservationIgnored private var isOpen = false

    /// `settings` nil keeps the choices for this session only; `sleep` is the focus square's clock (tests inject one).
    public init(
        capture: any CameraCapturing,
        authorization: any CameraAuthorizing,
        settings: (any CameraSettingsStoring)?,
        store: CameraCaptureStore,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.capture = capture
        self.authorization = authorization
        self.settings = settings
        self.store = store
        self.sleep = sleep
        let saved = settings?.read() ?? .defaults
        flash = saved.flash
        showsGrid = saved.showsGrid
    }

    /// The pill drawn checked (white with dark ink).
    public var selectedPill: CameraZoomPill? {
        CameraLensPills.selected(in: pills, zoomFactor: zoomFactor)
    }

    // MARK: Lifecycle

    /// Opens the camera: asks for access the first time, then configures the session rear / 1× / Photo. Denied or
    /// restricted access configures nothing.
    public func open() async {
        guard !isOpen else { return }
        isOpen = true
        switch authorization.status() {
        case .authorized:
            permission = .authorized
        case .notDetermined:
            permission = await authorization.request() ? .authorized : .denied
        case .denied:
            permission = .denied
        }
        guard permission == .authorized else { return }
        position = .back
        mode = .photo
        zoomFactor = 1
        await reconfigure()
    }

    /// Closes the sheet (Close, or a swipe down): discards any capture and stops the session.
    public func close() async {
        if let review {
            store.discard(review)
            self.review = nil
        }
        store.discardAll()
        focusTask?.cancel()
        focusTask = nil
        focus = nil
        guard isOpen else { return }
        isOpen = false
        if permission == .authorized {
            await capture.stop()
        }
    }

    // MARK: Controls

    /// Flash: Auto → On → Off → Auto, saved at once.
    public func cycleFlash() {
        flash = flash.next
        save()
    }

    /// Grid: toggles the rule-of-thirds overlay, saved at once.
    public func toggleGrid() {
        showsGrid.toggle()
        save()
    }

    /// The Photo / Video switch: only `availableModes` select (Video is inert until MSGR-31.4-IOS).
    public func selectMode(_ mode: CameraMode) {
        guard Self.availableModes.contains(mode) else { return }
        self.mode = mode
    }

    /// A zoom pill tap.
    public func selectPill(_ pill: CameraZoomPill) async {
        guard pills.contains(pill) else { return }
        zoomFactor = pill.zoomFactor
        await capture.setZoom(zoomFactor)
    }

    /// A pinch's progress: `scale` relative to where the pinch started, zoomed smoothly within the pills' range.
    public func pinchChanged(scale: Double) async {
        let start = pinchStart ?? zoomFactor
        pinchStart = start
        let range = CameraLensPills.zoomRange(for: pills)
        zoomFactor = min(max(start * scale, range.lowerBound), range.upperBound)
        await capture.setZoom(zoomFactor)
    }

    /// The pinch ended.
    public func pinchEnded() {
        pinchStart = nil
    }

    /// Flip camera: rear ↔ front, back at 1× on the new camera's lenses.
    public func flip() async {
        guard permission == .authorized, review == nil else { return }
        position = position == .back ? .front : .back
        zoomFactor = 1
        await reconfigure()
    }

    /// The shutter in Photo mode: takes one photo, writes it to the protected store and opens review. A failed capture
    /// (or write) opens nothing and writes nothing.
    public func shutterTapped() async {
        guard permission == .authorized, mode == .photo, review == nil, !isCapturing else { return }
        isCapturing = true
        captureFailed = false
        defer { isCapturing = false }
        var lowLight = false
        if position == .front, flash == .auto {
            lowLight = await capture.isLowLight()
        }
        if CameraFlashPolicy.usesScreenFlash(flash: flash, position: position, lowLight: lowLight) {
            // The white screen is drawn before the frame is taken, so it lights the face.
            isScreenFlashing = true
            await sleep(CameraFlashPolicy.screenFlashLead)
        }
        defer { isScreenFlashing = false }
        do {
            let bytes = try await capture.capturePhoto(flash: CameraFlashPolicy.deviceFlash(flash, position: position))
            review = try store.write(bytes)
        } catch {
            captureFailed = true
        }
    }

    /// A photo chosen in the out-of-process picker goes to review like a capture.
    public func picked(_ data: Data) {
        guard review == nil else { return }
        do {
            review = try store.write(data)
            captureFailed = false
        } catch {
            captureFailed = true
        }
    }

    /// Back from review: discards the capture and returns to the camera.
    public func backFromReview() {
        guard let review else { return }
        store.discard(review)
        self.review = nil
    }

    // MARK: Private

    private func reconfigure() async {
        pills = await CameraLensPills.pills(for: capture.lenses(at: position))
        let configuration = CameraConfiguration(position: position, zoomFactor: zoomFactor, mode: mode)
        do {
            try await capture.configure(configuration)
        } catch {
            // No usable camera (the simulator without a fixture): the same in-screen message as a refusal.
            permission = .denied
        }
    }

    private func save() {
        settings?.write(CameraSettings(flash: flash, showsGrid: showsGrid))
    }
}

/// MSGR-31.2-IOS's flash rules, pure: Auto fires only in low light, On on every photo, Off never. The rear camera hands
/// the setting to the device (`AVCapturePhotoSettings.flashMode` measures the light); the front camera has no flash,
/// so it lights the face with a full-screen white screen flash instead, and tells the device Off.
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
}
