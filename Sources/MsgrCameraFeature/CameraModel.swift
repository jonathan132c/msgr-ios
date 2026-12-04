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
/// to the camera, and closing the sheet discards it too. Focus and exposure live in CameraModel+Focus.swift; video
/// recording (MSGR-31.4-IOS: Video mode's two taps, Photo mode's hold, the one-minute limit on the injected `tick`
/// clock, interruptions) in CameraModel+Recording.swift; QR code detection (MSGR-31.12-IOS) in CameraModel+QR.swift.
@MainActor
@Observable
public final class CameraModel {
    /// The modes the switch selects: Photo and (MSGR-31.4-IOS) Video.
    public static let availableModes: Set<CameraMode> = [.photo, .video]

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
    public internal(set) var review: CameraCapture?
    /// Whether a photo is being taken (a second shutter tap is ignored meanwhile).
    public private(set) var isCapturing = false
    /// Whether the last capture failed (the camera stays open; nothing is written).
    public private(set) var captureFailed = false
    /// Whether the front camera's full-screen white screen flash is up.
    public private(set) var isScreenFlashing = false
    /// The focus square, or nil (CameraModel+Focus.swift).
    public internal(set) var focus: CameraFocus?
    /// Whether a clip is recording (MSGR-31.4-IOS, CameraModel+Recording.swift).
    public internal(set) var isRecording = false
    /// The recording clock's whole seconds since the clip started.
    public internal(set) var recordingElapsed = 0
    /// Whether the clip records without sound (microphone access refused).
    public internal(set) var recordsWithoutSound = false
    /// Whether the clip is Photo mode's hold (it stops on release, not on a tap).
    public internal(set) var isRecordingHeld = false
    /// Whether the failure showing is a clip's (its own text) rather than a photo's.
    public internal(set) var failureWasRecording = false

    @ObservationIgnored let capture: any CameraCapturing
    @ObservationIgnored private let authorization: any CameraAuthorizing
    @ObservationIgnored private let settings: (any CameraSettingsStoring)?
    @ObservationIgnored let store: CameraCaptureStore
    @ObservationIgnored let sleep: @Sendable (Duration) async -> Void
    /// MSGR-31.4-IOS: the microphone permission, the recording clock (one call per `CameraRecording.tick`), the live
    /// region's announcer, and where the interruptions that stop a clip are posted.
    @ObservationIgnored let microphone: any MicrophoneAuthorizing
    @ObservationIgnored let tick: @Sendable (Duration) async -> Void
    @ObservationIgnored let announce: @MainActor (String) -> Void
    @ObservationIgnored let notifications: NotificationCenter
    @ObservationIgnored let interruptionNames: [Notification.Name]
    @ObservationIgnored var recordingPhase: RecordingPhase = .idle
    /// A stop asked for while the clip was still starting (a hold released at once): applied once it started.
    @ObservationIgnored var stopRequested = false
    /// The microphone prompt is up: the app resigning active for it is not an interruption.
    @ObservationIgnored var askingMicrophone = false
    /// The file the clip is recorded into, deleted when the clip cannot be finished.
    @ObservationIgnored var recordingFile: URL?
    /// The recording clock's loop; cancelled when the clip stops.
    @ObservationIgnored var recordingTask: Task<Void, Never>?
    /// The stop in flight (a tap, a release, the limit or an interruption); tests await it.
    @ObservationIgnored var recordingStopTask: Task<Void, Never>?
    @ObservationIgnored var interruptionObservers: [any NSObjectProtocol] = []
    @ObservationIgnored var focusTask: Task<Void, Never>?
    /// The one zoom write in flight: each new zoom replaces it and runs after it, so the device ends on the last
    /// factor.
    @ObservationIgnored var zoomTask: Task<Void, Never>?
    /// The one recording-torch write in flight (a Flash change mid-clip, MSGR-31.4-IOS): each new one runs after it,
    /// so the torch ends on the last choice; tests await it.
    @ObservationIgnored var recordingTorchTask: Task<Void, Never>?
    /// The off-main delete Back started (MSGR-11.216-IOS); tests await it.
    @ObservationIgnored var discardTask: Task<Void, Never>?
    /// The timer that takes a capture failure down after `captureFailureDisplay` (MSGR-11.216-IOS).
    @ObservationIgnored var failureTask: Task<Void, Never>?
    @ObservationIgnored private var pinchStart: Double?
    @ObservationIgnored private(set) var isOpen = false
    /// Bumped by every open and close, so an `open()` resuming after a close (or a reopen) configures nothing.
    @ObservationIgnored private(set) var session = 0
    @ObservationIgnored var isWriting = false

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
    /// MSGR-31.4-IOS: `microphone` is asked on the first clip (none wired records silently), `tick` is the recording
    /// clock, `announce` posts the live region's announcements, and `interruptionNames` posted on `notifications`
    /// (the app resigning active, the capture session interrupted) stop a clip and keep it.
    public init(
        capture: any CameraCapturing,
        authorization: any CameraAuthorizing,
        settings: (any CameraSettingsStoring)?,
        store: CameraCaptureStore,
        qrClassifier: (any CameraQRClassifying)? = nil,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        microphone: any MicrophoneAuthorizing = NoMicrophone(),
        tick: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        announce: @escaping @MainActor (String) -> Void = CameraModel.postAnnouncement,
        notifications: NotificationCenter = .default,
        interruptionNames: [Notification.Name] = CameraModel.interruptionNotifications
    ) {
        self.capture = capture
        self.authorization = authorization
        self.settings = settings
        self.store = store
        self.qrClassifier = qrClassifier
        self.sleep = sleep
        self.microphone = microphone
        self.tick = tick
        self.announce = announce
        self.notifications = notifications
        self.interruptionNames = interruptionNames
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
        observeInterruptions()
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
        stopObservingInterruptions()
        // A clip still recording is stopped and deleted with the rest (closing discards every capture).
        await abandonRecording()
        // The session stops before the off-main delete, so a reopen while the delete runs is never stopped by this
        // (earlier) close.
        if wasOpen, permission == .authorized {
            await capture.stop()
        }
        let store = store
        await Task.detached {
            if let discarded {
                store.discard(discarded)
            }
            store.discardAll()
        }.value
    }

    // MARK: Controls

    /// Flash: Auto → On → Off → Auto, saved at once. Mid-clip the recording torch follows it at once (MSGR-31.4-IOS).
    public func cycleFlash() {
        flash = flash.next
        save()
        recordingFlashChanged()
    }

    /// Grid: toggles the rule-of-thirds overlay, saved at once.
    public func toggleGrid() {
        showsGrid.toggle()
        save()
    }

    /// The Photo / Video switch: only `availableModes` select. Switching while a clip records never discards it — the
    /// clip keeps recording until the shutter (or the limit) stops it (MSGR-31.4-IOS).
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

    /// Flip camera: rear ↔ front, back at 1× on the new camera's lenses. While a clip records this is only the
    /// session's `configure` — the recording goes on into the same file (one continuous clip, MSGR-31.4-IOS).
    public func flip() async {
        guard permission == .authorized, review == nil, isOpen,
              recordingPhase == .idle || recordingPhase == .recording
        else { return }
        position = position == .back ? .front : .back
        zoomFactor = 1
        clearQRChip()
        await reconfigure(session)
    }

    /// The shutter: while a clip records (or starts) a tap stops it; otherwise Video mode starts a clip
    /// (CameraModel+Recording.swift) and Photo mode takes one photo, writes it to the protected store and opens review.
    /// A failed capture (or write) opens nothing and writes nothing.
    public func shutterTapped() async {
        if recordingPhase != .idle {
            await stopRecording()
            return
        }
        if mode == .video {
            await startRecording()
            return
        }
        guard permission == .authorized, review == nil, !isCapturing, !isWriting else { return }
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
        guard review == nil, !isCapturing, !isWriting, recordingPhase == .idle else { return }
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

    // MARK: Private

    /// Whether the open that took `token` is still the sheet on screen.
    func isCurrent(_ token: Int) -> Bool {
        isOpen && session == token
    }

    /// Writes `bytes` to the protected store OFF the main actor (multi-MB file I/O never blocks the shutter → review
    /// path), then opens review — unless the sheet closed meanwhile, which deletes the file instead.
    private func toReview(_ bytes: Data) async throws {
        isWriting = true
        defer { isWriting = false }
        let token = session
        let store = store
        let written = try await Task.detached { try store.write(bytes) }.value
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

// MARK: Capture failure

public extension CameraModel {
    /// How long a capture failure shows in the status line before the idle line returns (MSGR-11.216-IOS; derived — the
    /// artboard draws no failure state). The next shutter tap or pick still clears it at once.
    static let captureFailureDisplay: Duration = .seconds(4)
}

extension CameraModel {
    /// Shows the failure (a clip's text when `recording`) and starts its display timer on the injected clock.
    func showCaptureFailure(recording: Bool = false) {
        failureTask?.cancel()
        failureWasRecording = recording
        captureFailed = true
        failureTask = Task { [weak self, sleep] in
            await sleep(Self.captureFailureDisplay)
            guard !Task.isCancelled else { return }
            self?.captureFailed = false
        }
    }

    /// Clears the failure at once (a new shutter tap or a successful pick) and stops its timer.
    func clearCaptureFailure() {
        failureTask?.cancel()
        failureTask = nil
        captureFailed = false
    }
}
