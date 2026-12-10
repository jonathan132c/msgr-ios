import Foundation
import MsgrCameraFeature
import SwiftUI

/// The production flash / grid store (MSGR-31.2-IOS): two values in the app's standard defaults, per device. They are
/// display choices, never a credential or message content, so — like the Appearance choice (`DefaultsAppearanceMemo`)
/// — defaults, not the encrypted database, sync or a backup. Nothing saved (or an unknown value) is Auto / grid off.
struct DefaultsCameraMemo: CameraSettingsStoring {
    static let flashKey = "msgr.camera.flash"
    static let gridKey = "msgr.camera.grid"

    /// The defaults suite; nil is `UserDefaults.standard` (tests pass their own throwaway suite).
    var suiteName: String?

    func read() -> CameraSettings {
        CameraSettings(
            flash: defaults.string(forKey: Self.flashKey).flatMap(CameraFlash.init(rawValue:)) ?? .auto,
            showsGrid: defaults.bool(forKey: Self.gridKey)
        )
    }

    func write(_ settings: CameraSettings) {
        defaults.set(settings.flash.rawValue, forKey: Self.flashKey)
        defaults.set(settings.showsGrid, forKey: Self.gridKey)
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}

/// The DEBUG UI-test launch's store: one small file (`camera-settings`, `<flash> <grid>`) in the pinned throwaway store
/// directory (`-msgr-ui-test-store <name>`), so a relaunch reads back what the test chose while a UI-test launch never
/// touches the real defaults (the `FileAppearanceMemo` pattern).
struct FileCameraMemo: CameraSettingsStoring {
    let directory: URL

    private var url: URL {
        directory.appendingPathComponent("camera-settings", isDirectory: false)
    }

    func read() -> CameraSettings {
        guard let data = try? Data(contentsOf: url), let text = String(bytes: data, encoding: .utf8) else {
            return .defaults
        }
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count == 2, let flash = CameraFlash(rawValue: parts[0]) else { return .defaults }
        return CameraSettings(flash: flash, showsGrid: parts[1] == "grid")
    }

    func write(_ settings: CameraSettings) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = "\(settings.flash.rawValue) \(settings.showsGrid ? "grid" : "nogrid")"
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}

/// One open of the camera sheet: its model and the preview slot, identified so the chat list's `fullScreenCover(item:)`
/// presents a fresh model per open.
struct CameraSession: Identifiable {
    let id = UUID()
    let model: CameraModel
    let preview: CameraPreviewSurface?
    /// The review slot: MSGR-31.14-IOS's review-and-send screen over this launch's send seams.
    var review: @MainActor (CameraModel, @escaping @MainActor () -> Void) -> AnyView
        = CameraScreenView.placeholderReview
    /// MSGR-31.10-IOS: where this open sends (`CameraSendDestination`), as the review slot was built with.
    let destination: CameraSendDestination
    /// MSGR-31.10-IOS: the photo picker button's replacement (the Stories entry's story composer), nil to keep it.
    var pickerOverride: (@MainActor () -> Void)?
    var photoLibraryOnly = false
    #if DEBUG
        /// MSGR-31.16-IOS: the capture directory a `-msgr-ui-test-camera` launch's `UITestCameraStoreProbe` counts.
        var storeProbeDirectory: URL?
    #endif
}

/// The camera's composition (MSGR-31.2-IOS): the chat list's Camera button builds one `CameraSession` here. Production
/// uses the ONE `LiveCameraCapture` (kept for the process, so a second open reuses the configured session) and the live
/// camera and (MSGR-31.4-IOS) microphone permissions; a DEBUG UI-test launch with `-msgr-ui-test-camera` gets the
/// scripted fixture device, microphone and recording clock instead (the
/// simulator has no camera). Every capture goes to `CameraCaptureStore` in the app's temporary directory, which the
/// cold-launch purge sweeps (`AppEnvironment.purgeLeftoverPlaintext`).
@MainActor
enum CameraWiring {
    #if os(iOS)
        /// The process's one capture session.
        static let liveCapture = LiveCameraCapture()
    #endif

    /// MSGR-31.12-IOS: `qrClassifier` names the QR codes the session decodes (`CameraQRActions.classifier`).
    /// MSGR-31.10-IOS: the ONE camera entry for the chat list, a conversation and the Stories tab — `destination` (no
    /// default) only decides the review's recipients (`CameraScreenView.sendReview(seams:destination:)`), so the three
    /// entries share the capture, edit and privacy code; `pickerOverride` replaces the photo picker button's action.
    /// `seams` is the review's send seams, nil for this launch's (`sendSeams()`; tests pass their own). `detectsQR`
    /// false reads no QR code, so an entry with no chip actions draws no chip.
    static func makeSession(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        qrClassifier: (any CameraQRClassifying)? = nil,
        detectsQR: Bool = true,
        destination: CameraSendDestination,
        pickerOverride: (@MainActor () -> Void)? = nil,
        seams: CameraSendSeams? = nil
    ) -> CameraSession {
        let parts = makeModel(arguments: arguments, qrClassifier: qrClassifier, detectsQR: detectsQR)
        var session = CameraSession(
            model: parts.model,
            preview: parts.preview,
            review: CameraScreenView.sendReview(seams: seams ?? sendSeams(), destination: destination),
            destination: destination,
            pickerOverride: pickerOverride
        )
        #if DEBUG
            session.storeProbeDirectory = parts.probeDirectory
        #else
            _ = parts.probeDirectory
        #endif
        return session
    }

    /// The camera model, preview slot and (MSGR-31.16-IOS) store-probe directory for this launch: the scripted fixture
    /// in a DEBUG UI-test launch with `-msgr-ui-test-camera` (after the launch's one capture purge), else the live
    /// capture (none on macOS) and no probe directory.
    private struct ModelParts {
        let model: CameraModel
        let preview: CameraPreviewSurface?
        let probeDirectory: URL?
    }

    private static func makeModel(
        arguments: [String],
        qrClassifier: (any CameraQRClassifying)?,
        detectsQR: Bool
    ) -> ModelParts {
        let store = CameraCaptureStore()
        let settings = settingsStore(arguments: arguments)
        #if DEBUG
            if let fixture = UITestCameraFixture.requested(arguments: arguments) {
                UITestCameraFixture.launchPurge
                let model = CameraModel(
                    capture: fixture.capture,
                    authorization: fixture.authorization,
                    settings: settings,
                    store: store,
                    qrClassifier: qrClassifier,
                    detectsQR: detectsQR,
                    microphone: fixture.microphone,
                    tick: UITestCameraClock.requested(arguments: arguments),
                    captureKind: UITestCameraFixture.captureKind(arguments: arguments)
                )
                return ModelParts(model: model, preview: fixture.preview, probeDirectory: store.directory)
            }
        #endif
        #if os(iOS)
            let model = CameraModel(
                capture: liveCapture,
                authorization: LiveCameraAuthorization(),
                settings: settings,
                store: store,
                qrClassifier: qrClassifier,
                detectsQR: detectsQR,
                microphone: LiveMicrophoneAuthorization()
            )
            return ModelParts(model: model, preview: liveCapture.preview, probeDirectory: nil)
        #else
            let model = CameraModel(
                capture: NoCameraCapture(), authorization: NoCameraAuthorization(), settings: settings,
                store: store, qrClassifier: qrClassifier, detectsQR: detectsQR
            )
            return ModelParts(model: model, preview: nil, probeDirectory: nil)
        #endif
    }

    /// This launch's flash / grid store: the standard defaults, or — in a DEBUG UI-test launch, which never touches
    /// them — a file in the pinned store directory, else none (session only).
    static func settingsStore(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> (any CameraSettingsStoring)? {
        #if DEBUG
            if UITestLaunchMode.isActive(arguments: arguments) {
                return UITestLaunchMode.pinnedStoreDirectory(arguments: arguments).map(FileCameraMemo.init(directory:))
            }
        #endif
        return DefaultsCameraMemo()
    }

    /// Open Settings on the denied message: the app's own Settings page.
    static func openSettings() {
        AppEnvironment.openSystemSettings()
    }
}

#if !os(iOS)
    /// macOS has no camera screen: the shell still builds (`swift build`), and the sheet shows the denied message.
    struct NoCameraCapture: CameraCapturing {
        func lenses(at _: CameraPosition) async -> [CameraLens] {
            []
        }

        func configure(_: CameraConfiguration) async throws {
            throw CameraCaptureError.unavailable
        }

        func setZoom(_: Double) async {}
        func focus(at _: CGPoint, locked _: Bool) async {}
        func isLowLight() async -> Bool {
            false
        }

        func capturePhoto(flash _: CameraFlash) async throws -> Data {
            throw CameraCaptureError.unavailable
        }

        func startRecording(
            to _: URL, settings _: CameraRecordingSettings, torch _: Bool, audio _: Bool
        ) async throws {
            throw CameraCaptureError.unavailable
        }

        func stopRecording() async throws -> URL {
            throw CameraCaptureError.noClip
        }

        func setRecordingTorch(_: Bool) async {}
        func stop() async {}

        /// No camera, so no code is ever decoded: a stream that has already finished.
        func qrCodes() -> AsyncStream<String> {
            AsyncStream { $0.finish() }
        }
    }

    struct NoCameraAuthorization: CameraAuthorizing {
        func status() -> CameraPermission {
            .denied
        }

        func request() async -> Bool {
            false
        }
    }
#endif
