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
/// to the camera, and closing the sheet discards it too. Focus and exposure live in CameraModel+Focus.swift; QR code
/// detection (MSGR-31.12-IOS) in CameraModel+QR.swift.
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
    /// What a shutter capture is: a photo until MSGR-31.4-IOS records video (a DEBUG fixture may script a clip,
    /// MSGR-31.14-IOS).
    @ObservationIgnored let captureKind: CameraCaptureKind
    @ObservationIgnored var focusTask: Task<Void, Never>?
    /// The one zoom write in flight: each new zoom replaces it and runs after it, so the device ends on the last
    /// factor.
    @ObservationIgnored var zoomTask: Task<Void, Never>?
    /// The off-main delete Back started (MSGR-11.216-IOS); tests await it.
    @ObservationIgnored var discardTask: Task<Void, Never>?
    /// The timer that takes a capture failure down after `captureFailureDisplay` (MSGR-11.216-IOS).
    @ObservationIgnored var failureTask: Task<Void, Never>?
    @ObservationIgnored private var pinchStart: Double?
    @ObservationIgnored private(set) var isOpen = false
    /// Bumped by every open and close, so an `open()` resuming after a close (or a reopen) configures nothing.
    @ObservationIgnored private(set) var session = 0
    @ObservationIgnored private var isWriting = false
    /// The capture files handed to a send (`handOffReview`); closing the sheet never deletes them.
    @ObservationIgnored private var handedOff: Set<URL> = []

    /// MSGR-31.12-IOS: the chip for the last QR code the session decoded, or nil (CameraModel+QR.swift).
    public internal(set) var qrChip: CameraQRChip?
    /// The shell's classifier; nil shows every code as `.text` (its text with Copy only).
    @ObservationIgnored let qrClassifier: (any CameraQRClassifying)?
    /// The task reading the session's decoded codes, from a granted open until close.
    @ObservationIgnored var qrTask: Task<Void, Never>?
    /// The code being classified now, so the same code decoded on every frame is classified once.
    @ObservationIgnored var qrPending: String?
    /// Bumped whenever the chip is cleared (close, Flip, review), so a classification that finishes later sets nothing.
    @ObservationIgnored var qrEpoch = 0

    /// `settings` nil keeps the choices for this session only; `sleep` is the focus square's clock (tests inject one).
    /// `qrClassifier` names decoded QR codes (MSGR-31.12-IOS; the shell's, nil in previews).
    public init(
        capture: any CameraCapturing,
        authorization: any CameraAuthorizing,
        settings: (any CameraSettingsStoring)?,
        store: CameraCaptureStore,
        qrClassifier: (any CameraQRClassifying)? = nil,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        captureKind: CameraCaptureKind = .photo
    ) {
        self.capture = capture
        self.captureKind = captureKind
        self.authorization = authorization
        self.settings = settings
        self.store = store
        self.qrClassifier = qrClassifier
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
    /// restricted access configures nothing. A close that lands while this waits (on the prompt or the lens query)
    /// wins: nothing is configured afterwards, so no session runs without the sheet.
    public func open() async {
        guard !isOpen else { return }
        isOpen = true
        session += 1
        let token = session
        switch authorization.status() {
        case .authorized:
            permission = .authorized
        case .notDetermined:
            permission = await authorization.request() ? .authorized : .denied
        case .denied:
            permission = .denied
        }
        guard permission == .authorized, isCurrent(token) else { return }
        position = .back
        mode = .photo
        zoomFactor = 1
        await reconfigure(token)
        // MSGR-31.12-IOS: QR codes are read while the camera is open; there is no separate mode.
        if permission == .authorized, isCurrent(token) {
            startQRDetection(token)
        }
    }

    /// Closes the sheet (Close, or a swipe down): discards any capture and stops the session.
    public func close() async {
        stopQRDetection()
        let discarded = review
        review = nil
        focusTask?.cancel()
        focusTask = nil
        focus = nil
        zoomTask?.cancel()
        zoomTask = nil
        let wasOpen = isOpen
        isOpen = false
        session += 1
        // The session stops before the off-main delete, so a reopen while the delete runs is never stopped by this
        // (earlier) close.
        if wasOpen, permission == .authorized {
            await capture.stop()
        }
        let store = store
        let kept = handedOff
        await Task.detached {
            if let discarded, !kept.contains(discarded.fileURL) {
                store.discard(discarded)
            }
            store.discardAll(keeping: kept)
        }.value
    }

    /// Send (MSGR-31.14-IOS): the capture under review now belongs to the send, which deletes its file once the send
    /// finished and keeps it when the upload failed — so the close that follows Send never deletes it.
    public func handOffReview() {
        guard let review else { return }
        handedOff.insert(review.fileURL)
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
        applyZoom()
        await zoomTask?.value
    }

    /// A pinch's progress: `scale` relative to where the pinch started, zoomed smoothly within the pills' range. The
    /// state changes synchronously (so `pinchEnded` always lands after it); the device write joins the one zoom chain.
    public func pinchChanged(scale: Double) {
        let start = pinchStart ?? zoomFactor
        pinchStart = start
        let range = CameraLensPills.zoomRange(for: pills)
        zoomFactor = min(max(start * scale, range.lowerBound), range.upperBound)
        applyZoom()
    }

    /// The pinch ended.
    public func pinchEnded() {
        pinchStart = nil
    }

    /// Flip camera: rear ↔ front, back at 1× on the new camera's lenses.
    public func flip() async {
        guard permission == .authorized, review == nil, isOpen else { return }
        position = position == .back ? .front : .back
        zoomFactor = 1
        clearQRChip()
        await reconfigure(session)
    }

    /// The shutter in Photo mode: takes one photo, writes it to the protected store and opens review. A failed capture
    /// (or write) opens nothing and writes nothing.
    public func shutterTapped() async {
        guard permission == .authorized, mode == .photo, review == nil, !isCapturing, !isWriting else { return }
        isCapturing = true
        clearCaptureFailure()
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
            try await toReview(bytes)
        } catch {
            showCaptureFailure()
        }
    }

    /// A photo chosen in the out-of-process picker goes to review like a capture.
    public func picked(_ data: Data) async {
        guard review == nil, !isCapturing, !isWriting else { return }
        do {
            try await toReview(data)
            clearCaptureFailure()
        } catch {
            showCaptureFailure()
        }
    }

    /// Back from review: returns to the camera at once and deletes the capture's file OFF the main actor, like every
    /// other store call here (MSGR-11.216-IOS: the delete ran synchronously on the main actor). The delete names only
    /// this capture's file, so a new capture written meanwhile is never touched.
    public func backFromReview() {
        guard let review else { return }
        self.review = nil
        let store = store
        discardTask = Task.detached { store.discard(review) }
    }

    // MARK: Capture failure

    /// How long a capture failure shows in the status line before the idle line returns (MSGR-11.216-IOS; derived — the
    /// artboard draws no failure state). The next shutter tap or pick still clears it at once.
    public static let captureFailureDisplay: Duration = .seconds(4)

    /// Shows the failure and starts its display timer on the injected clock.
    private func showCaptureFailure() {
        failureTask?.cancel()
        captureFailed = true
        failureTask = Task { [weak self, sleep] in
            await sleep(Self.captureFailureDisplay)
            guard !Task.isCancelled else { return }
            self?.captureFailed = false
        }
    }

    /// Clears the failure at once (a new shutter tap or a successful pick) and stops its timer.
    private func clearCaptureFailure() {
        failureTask?.cancel()
        failureTask = nil
        captureFailed = false
    }

    // MARK: Private

    /// Whether the open that took `token` is still the sheet on screen.
    private func isCurrent(_ token: Int) -> Bool {
        isOpen && session == token
    }

    /// Writes `bytes` to the protected store OFF the main actor (multi-MB file I/O never blocks the shutter → review
    /// path), then opens review — unless the sheet closed meanwhile, which deletes the file instead.
    private func toReview(_ bytes: Data) async throws {
        isWriting = true
        defer { isWriting = false }
        let token = session
        let store = store
        let kind = captureKind
        let written = try await Task.detached { try store.write(bytes, kind: kind) }.value
        guard isCurrent(token) else {
            await Task.detached { store.discard(written) }.value
            return
        }
        review = written
        clearQRChip()
    }

    /// Queues the current `zoomFactor` behind the zoom write in flight and cancels the superseded one: a write that has
    /// not started yet is skipped, and writes reach the device in order, so it settles on the newest factor.
    private func applyZoom() {
        let factor = zoomFactor
        let previous = zoomTask
        previous?.cancel()
        let capture = capture
        zoomTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await capture.setZoom(factor)
        }
    }

    /// Configures the session for the open that took `token`; a close (or reopen) during either await configures
    /// nothing, and a close during the configure itself stops the session it started.
    private func reconfigure(_ token: Int) async {
        let lenses = await capture.lenses(at: position)
        guard isCurrent(token) else { return }
        pills = CameraLensPills.pills(for: lenses)
        let configuration = CameraConfiguration(position: position, zoomFactor: zoomFactor, mode: mode)
        do {
            try await capture.configure(configuration)
        } catch {
            // No usable camera (the simulator without a fixture): the same in-screen message as a refusal.
            if isCurrent(token) {
                permission = .denied
            }
            return
        }
        if !isOpen {
            await capture.stop()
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
