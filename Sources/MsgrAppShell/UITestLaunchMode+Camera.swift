#if DEBUG
    import CoreGraphics
    import Foundation
    import ImageIO
    import MsgrCameraFeature
    import SwiftUI
    import UniformTypeIdentifiers

    /// DEBUG builds only (MSGR-31.2-IOS): `-msgr-ui-test-camera fixture|denied|lenses-wide-tele` replaces the camera's
    /// device with a scripted one, because the simulator has no camera (MSGR-31.12-IOS adds `qr-link|qr-username|
    /// qr-group|qr-group-expired|qr-safety|qr-url`: `fixture` plus one scripted QR code,
    /// UITestLaunchMode+CameraQR.swift). `fixture` grants access and offers the ultra-wide, wide and telephoto lenses;
    /// `lenses-wide-tele` offers only wide + telephoto (no `.5` pill); `denied`
    /// answers camera access as denied without any system prompt. A shutter tap returns `UITestCameraFixture.photo`
    /// (`photoWidth` × `photoHeight` pixels), so the review can be checked for exactly that image. Compiled out of
    /// Release; never touches a real camera or the photo library. MSGR-31.4-IOS: its clips and granted microphone are
    /// scripted too (`FixtureCameraCapture`, `FixtureMicrophoneAuthorization`; `UITestCameraClock` steps the timer).
    struct UITestCameraFixture {
        static let argument = "-msgr-ui-test-camera"
        /// The fixture photo's size: odd on purpose, so the review's `width×height` value names this image.
        static let photoWidth = 30
        static let photoHeight = 40

        let capture: any CameraCapturing
        let authorization: any CameraAuthorizing
        let preview: CameraPreviewSurface?
        /// MSGR-31.4-IOS: the scripted microphone — granted, so a fixture clip's status line shows only the timer.
        var microphone: any MicrophoneAuthorizing = FixtureMicrophoneAuthorization()

        /// The fixture the launch arguments ask for, or nil (the live camera).
        static func requested(arguments: [String] = ProcessInfo.processInfo.arguments) -> UITestCameraFixture? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1)
            else { return nil }
            let value = arguments[index + 1]
            if let qr = UITestCameraQRFixture(rawValue: value) {
                let frame = UITestCameraQRFrame.png(for: qr.code)
                return granted(lenses: [.ultraWide, .wide, .telephoto], qrFrame: frame)
            }
            switch value {
            case "fixture":
                return granted(lenses: [.ultraWide, .wide, .telephoto])
            case "lenses-wide-tele":
                return granted(lenses: [.wide, .telephoto])
            case "denied":
                return UITestCameraFixture(
                    capture: FixtureCameraCapture(backLenses: []),
                    authorization: FixtureCameraAuthorization(permission: .denied),
                    preview: nil
                )
            default:
                return nil
            }
        }

        /// MSGR-31.16-IOS: a UI-test launch skips the cold-launch purge (`AppEnvironment.purgeLeftoverPlaintext`), so
        /// the first fixture camera of the process sweeps the capture directory instead — what earlier launches on the
        /// same simulator kept (a UI-test send has no network, so its capture is kept as after a failed upload) never
        /// shows up in this launch's `ui-test-camera-store` count. Evaluated once per process, before any session.
        static let launchPurge: Void = CameraCaptureStore.purge()

        /// MSGR-31.14-IOS: `-msgr-ui-test-camera-capture video` makes the fixture's shutter capture a clip, so the
        /// review shows its muted looping player and asks "Discard video?" (no live recording until MSGR-31.4-IOS).
        static let captureArgument = "-msgr-ui-test-camera-capture"

        static func captureKind(arguments: [String] = ProcessInfo.processInfo.arguments) -> CameraCaptureKind {
            guard let index = arguments.firstIndex(of: captureArgument), arguments.indices.contains(index + 1),
                  let kind = CameraCaptureKind(rawValue: arguments[index + 1])
            else { return .photo }
            return kind
        }

        private static func granted(lenses: [CameraLens], qrFrame: Data? = nil) -> UITestCameraFixture {
            UITestCameraFixture(
                capture: FixtureCameraCapture(backLenses: lenses, qrFrame: qrFrame),
                authorization: FixtureCameraAuthorization(permission: .authorized),
                // The fixture "preview" is the artboard's scene alone (the viewfinder draws it under any preview).
                preview: CameraPreviewSurface { AnyView(EmptyView()) }
            )
        }

        /// A `photoWidth` × `photoHeight` PNG, drawn here so no fixture file ships in the app.
        static let photo: Data = {
            let data = NSMutableData()
            guard let context = CGContext(
                data: nil, width: photoWidth, height: photoHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return Data() }
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: photoWidth, height: photoHeight))
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { return Data() }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
            return data as Data
        }()
    }

    /// The scripted capture device: the lenses it was given, configure / zoom / focus accepted, every photo the fixture
    /// PNG. MSGR-31.4-IOS: a clip is a few placeholder bytes written into the store's reserved file when it stops, so
    /// review opens with a real file and nothing touches a camera or microphone. MSGR-31.12-IOS: with a `qrFrame` (a QR
    /// image, UITestCameraQRFrame) it is the fixture frame source — the image is decoded as soon as the camera asks for
    /// codes, each code read out of it is yielded, and the stream then stays open until the camera stops reading it.
    /// MSGR-11.218-IOS: the image stays in front of the fixture camera, so its codes are yielded again every
    /// `frameInterval`, as a live reader decodes a code frame after frame — and the chip's linger never runs out.
    final class FixtureCameraCapture: CameraCapturing, @unchecked Sendable {
        static let frameInterval: Duration = .milliseconds(250)

        let backLenses: [CameraLens]
        let qrFrame: Data?
        private let lock = NSLock()
        private var clipURL: URL?

        init(backLenses: [CameraLens], qrFrame: Data? = nil) {
            self.backLenses = backLenses
            self.qrFrame = qrFrame
        }

        func qrCodes() -> AsyncStream<String> {
            let codes = qrFrame.map(UITestCameraQRFrame.codes(in:)) ?? []
            return AsyncStream { continuation in
                guard !codes.isEmpty else { return }
                let frames = Task {
                    while !Task.isCancelled {
                        for code in codes {
                            continuation.yield(code)
                        }
                        try? await Task.sleep(for: Self.frameInterval)
                    }
                }
                continuation.onTermination = { _ in frames.cancel() }
            }
        }

        func startRecording(
            to url: URL, settings _: CameraRecordingSettings, torch _: Bool, audio _: Bool
        ) async throws {
            lock.withLock { clipURL = url }
        }

        func stopRecording() async throws -> URL {
            guard let url = lock.withLock({ () -> URL? in
                defer { clipURL = nil }
                return clipURL
            }) else { throw CameraCaptureError.noClip }
            try Data("msgr-ui-test-clip".utf8).write(to: url, options: .atomic)
            return url
        }

        func setRecordingTorch(_: Bool) async {}

        func lenses(at position: CameraPosition) async -> [CameraLens] {
            position == .back ? backLenses : [.wide]
        }

        func configure(_: CameraConfiguration) async throws {}
        func setZoom(_: Double) async {}
        func focus(at _: CGPoint, locked _: Bool) async {}
        func isLowLight() async -> Bool {
            false
        }

        func capturePhoto(flash _: CameraFlash) async throws -> Data {
            UITestCameraFixture.photo
        }

        func stop() async {}
    }

    /// The scripted permission: answers `permission` and never shows the system prompt.
    struct FixtureCameraAuthorization: CameraAuthorizing {
        let permission: CameraPermission

        func status() -> CameraPermission {
            permission
        }

        func request() async -> Bool {
            permission == .authorized
        }
    }

    /// The scripted microphone: granted, never a system prompt.
    struct FixtureMicrophoneAuthorization: MicrophoneAuthorizing {
        func status() -> CameraPermission {
            .authorized
        }

        func request() async -> Bool {
            true
        }
    }

    /// DEBUG builds only (MSGR-31.6-IOS): `-msgr-ui-test-camera-hd on|off|fail-cached-on|fail-none` scripts the
    /// launch's `GET /v1/config` outcome for the camera's HD default — fetched true / false, or a failed fetch over a
    /// cached true / no cache — and runs it through the production rule (`CameraHDDefault.record`) into this launch's
    /// memory cache. A UI-test launch never fetches; absent, nothing is cached, so HD starts off.
    enum UITestCameraHD {
        static let argument = "-msgr-ui-test-camera-hd"

        /// This launch's cache, seeded once from its arguments.
        static let memo: MemoryHDDefaultMemo = seeded(arguments: ProcessInfo.processInfo.arguments)

        static func seeded(arguments: [String]) -> MemoryHDDefaultMemo {
            let memo = MemoryHDDefaultMemo()
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return memo
            }
            switch arguments[index + 1] {
            case "on":
                CameraHDDefault.record(true, in: memo)
            case "off":
                CameraHDDefault.record(false, in: memo)
            case "fail-cached-on":
                memo.write(true)
                CameraHDDefault.record(nil, in: memo)
            default:
                CameraHDDefault.record(nil, in: memo)
            }
            return memo
        }
    }

    /// DEBUG builds only (MSGR-31.4-IOS): `-msgr-ui-test-camera-clock <n>` steps the recording clock `n` seconds at
    /// once and then holds it, so a UI test reads the recording state at exactly `n` s ("00:07 / 01:00") without
    /// racing real time. Absent, the clock is real.
    final class UITestCameraClock: @unchecked Sendable {
        static let argument = "-msgr-ui-test-camera-clock"

        private let lock = NSLock()
        private var remaining: Int

        init(steps: Int) {
            remaining = steps
        }

        /// The recording clock this launch asks for: the stepped one, or real time.
        static func requested(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> @Sendable (Duration) async -> Void {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1),
                  let steps = Int(arguments[index + 1])
            else { return { try? await Task.sleep(for: $0) } }
            let clock = UITestCameraClock(steps: steps)
            return { duration in await clock.tick(duration) }
        }

        /// One tick: returns at once while steps remain, then waits until the recording stops (its task is cancelled).
        func tick(_: Duration) async {
            let stepped = lock.withLock { () -> Bool in
                guard remaining > 0 else { return false }
                remaining -= 1
                return true
            }
            guard !stepped else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
#endif
