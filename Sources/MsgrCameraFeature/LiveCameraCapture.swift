#if os(iOS)
    import AVFoundation
    import SwiftUI
    import UIKit

    /// Camera access through AVFoundation (MSGR-31.2-IOS): `.authorized`, `.notDetermined` (asked once), and everything
    /// else (denied, restricted) as `.denied` — the QRCaptureView rule.
    public struct LiveCameraAuthorization: CameraAuthorizing {
        public init() {}

        public func status() -> CameraPermission {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: .authorized
            case .notDetermined: .notDetermined
            default: .denied
            }
        }

        public func request() async -> Bool {
            await AVCaptureDevice.requestAccess(for: .video)
        }
    }

    /// The production `CameraCapturing` (MSGR-31.2-IOS): ONE `AVCaptureSession` with one `AVCapturePhotoOutput` (and,
    /// since MSGR-31.12-IOS, one QR-only `AVCaptureMetadataOutput`), owned
    /// by the shell for the whole process so a second open in a session reuses the configured session (the warm start
    /// docs/manual-tests.md times). Modelled on MsgrDesign's QRCaptureView: `@unchecked Sendable` because every session
    /// and device call runs on ONE serial queue. It never keeps, logs or saves a frame — a photo is handed back as
    /// bytes, and no preview layer exists until the screen asks for one after access was granted.
    public final class LiveCameraCapture: CameraCapturing, @unchecked Sendable {
        /// The light level (ISO as a share of the format's maximum) at which Auto lights the front camera's screen
        /// flash. AVFoundation measures the rear flash's Auto itself; the front camera has no flash to ask.
        static let lowLightISOShare: Float = 0.8

        let session = AVCaptureSession()
        private let photoOutput = AVCapturePhotoOutput()
        /// MSGR-31.12-IOS: the one QR reader on the same session (QR only), added beside `photoOutput` and kept across
        /// Flip's input swap. Its delegate runs on `queue` and hands only the decoded text on.
        private let metadataOutput = AVCaptureMetadataOutput()
        private let qrReader = QRMetadataReader()
        let queue = DispatchQueue(label: "msgr.camera.capture")
        // Touched only on `queue`.
        var input: AVCaptureDeviceInput?
        private var position: CameraPosition = .back
        private var inFlight: [Int64: PhotoDelegate] = [:]
        /// MSGR-31.4-IOS (LiveCameraCapture+Recording.swift): the clip being written, its data outputs, the microphone
        /// input (only with microphone access) and whether Flash On asked for the torch. Touched only on `queue`.
        var recorder: MovieRecorder?
        var videoDataOutput: AVCaptureVideoDataOutput?
        var audioDataOutput: AVCaptureAudioDataOutput?
        var microphoneInput: AVCaptureDeviceInput?
        var wantsTorch = false
        /// Each position's built-in cameras, discovered ONCE per process (MSGR-11.216-IOS: every open, warm ones too,
        /// ran two `DiscoverySession` queries before `startRunning`). A phone's built-in cameras never change while the
        /// app runs, and this object lives for the whole process.
        private var discovered: [CameraPosition: [AVCaptureDevice]] = [:]

        /// Every device type `lenses(at:)` and `captureDevice(at:)` read, so one query answers both.
        private static let discoveryTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
            .builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera,
        ]

        public init() {}

        /// The preview slot: an `AVCaptureVideoPreviewLayer` over this session, built only when the screen draws it.
        public var preview: CameraPreviewSurface {
            CameraPreviewSurface { [session] in AnyView(CameraPreviewLayer(session: session)) }
        }

        public func lenses(at position: CameraPosition) async -> [CameraLens] {
            await (try? onQueue { [self] in
                devices(at: position).compactMap { device -> CameraLens? in
                    switch device.deviceType {
                    case .builtInUltraWideCamera: .ultraWide
                    case .builtInWideAngleCamera: .wide
                    case .builtInTelephotoCamera: .telephoto
                    default: nil
                    }
                }
            }) ?? []
        }

        public func configure(_ configuration: CameraConfiguration) async throws {
            try await onQueue { [self] in
                let device = try captureDevice(at: configuration.position)
                if input?.device.uniqueID != device.uniqueID {
                    session.beginConfiguration()
                    defer { session.commitConfiguration() }
                    // A clip recording keeps its video preset: a flip only swaps the camera under the same writer.
                    if recorder == nil {
                        session.sessionPreset = .photo
                    }
                    if let input {
                        setTorch(false, device: input.device)
                        session.removeInput(input)
                    }
                    let next = try AVCaptureDeviceInput(device: device)
                    guard session.canAddInput(next) else { throw CameraCaptureError.unavailable }
                    session.addInput(next)
                    if !session.outputs.contains(photoOutput) {
                        guard session.canAddOutput(photoOutput) else { throw CameraCaptureError.unavailable }
                        session.addOutput(photoOutput)
                    }
                    addQRReader()
                    input = next
                    if recorder != nil {
                        orientVideoConnection()
                        applyRecordingDevice()
                    }
                }
                position = configuration.position
                applyZoom(configuration.zoomFactor)
                if !session.isRunning {
                    session.startRunning()
                }
            }
        }

        public func setZoom(_ factor: Double) async {
            try? await onQueue { [self] in applyZoom(factor) }
        }

        public func focus(at point: CGPoint, locked: Bool) async {
            try? await onQueue { [self] in
                guard let device = input?.device else { return }
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                // The viewfinder is portrait; the sensor's point space is landscape-right.
                let sensorPoint = CGPoint(x: point.y, y: position == .front ? point.x : 1 - point.x)
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = sensorPoint
                    let mode: AVCaptureDevice.FocusMode = locked ? .autoFocus : .continuousAutoFocus
                    if device.isFocusModeSupported(mode) {
                        device.focusMode = mode
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = sensorPoint
                    let mode: AVCaptureDevice.ExposureMode = locked ? .autoExpose : .continuousAutoExposure
                    if device.isExposureModeSupported(mode) {
                        device.exposureMode = mode
                    }
                }
            }
        }

        public func isLowLight() async -> Bool {
            await (try? onQueue { [self] in
                guard let device = input?.device else { return false }
                return device.iso >= device.activeFormat.maxISO * Self.lowLightISOShare
            }) ?? false
        }

        public func capturePhoto(flash: CameraFlash) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    let settings = AVCapturePhotoSettings()
                    let mode = flash.captureFlashMode
                    if photoOutput.supportedFlashModes.contains(mode) {
                        settings.flashMode = mode
                    }
                    let id = settings.uniqueID
                    let delegate = PhotoDelegate { [weak self] result in
                        continuation.resume(with: result)
                        self?.release(id)
                    }
                    inFlight[id] = delegate
                    photoOutput.capturePhoto(with: settings, delegate: delegate)
                }
            }
        }

        public func stop() async {
            // The QR stream is left to the next open's `qrCodes()` to finish: finishing it here, after a quick reopen
            // took its fresh stream, would end the new one. A stopped session decodes nothing anyway.
            queue.async { [session] in session.stopRunning() }
        }

        public func qrCodes() -> AsyncStream<String> {
            qrReader.stream()
        }

        /// Adds the QR reader once (QR only; a device without metadata support simply never reports a code, and the
        /// camera works as before). Call only on `queue`, inside a configuration.
        private func addQRReader() {
            guard !session.outputs.contains(metadataOutput), session.canAddOutput(metadataOutput) else { return }
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(qrReader, queue: queue)
            if metadataOutput.availableMetadataObjectTypes.contains(.qr) {
                metadataOutput.metadataObjectTypes = [.qr]
            }
        }

        private func release(_ id: Int64) {
            queue.async { [self] in inFlight[id] = nil }
        }

        /// `position`'s built-in cameras: the cached discovery, queried on the first call only. Call only on `queue`.
        private func devices(at position: CameraPosition) -> [AVCaptureDevice] {
            if let cached = discovered[position] {
                return cached
            }
            let found = AVCaptureDevice.DiscoverySession(
                deviceTypes: Self.discoveryTypes, mediaType: .video, position: position.capturePosition
            ).devices
            discovered[position] = found
            return found
        }

        /// The rear camera's best virtual device (so the zoom crosses lenses smoothly), or the front wide camera. Call
        /// only on `queue`.
        private func captureDevice(at position: CameraPosition) throws -> AVCaptureDevice {
            let types: [AVCaptureDevice.DeviceType] = position == .back
                ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
                : [.builtInWideAngleCamera]
            let found = devices(at: position)
            for type in types {
                if let device = found.first(where: { $0.deviceType == type }) {
                    return device
                }
            }
            throw CameraCaptureError.unavailable
        }

        /// The pills' zoom (1 = the wide lens) in the device's terms: a virtual device with an ultra-wide starts at the
        /// ultra-wide, so its wide lens is its first switch-over factor.
        private func applyZoom(_ factor: Double) {
            guard let device = input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let hasUltraWide = device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
            let wide = hasUltraWide ? (device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 2) : 1
            let target = min(
                max(CGFloat(factor * wide), device.minAvailableVideoZoomFactor),
                device.maxAvailableVideoZoomFactor
            )
            device.videoZoomFactor = target
        }

        func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result { try body() })
                }
            }
        }
    }

    /// One photo's delegate, kept alive by `LiveCameraCapture.inFlight` until its bytes (or its error) arrive.
    private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
        private let finish: @Sendable (Result<Data, Error>) -> Void

        init(finish: @escaping @Sendable (Result<Data, Error>) -> Void) {
            self.finish = finish
        }

        func photoOutput(_: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            if let error {
                finish(.failure(error))
            } else if let data = photo.fileDataRepresentation() {
                finish(.success(data))
            } else {
                finish(.failure(CameraCaptureError.noImage))
            }
        }
    }

    /// The QR reader's delegate (MSGR-31.12-IOS): each decoded QR string goes to the one open stream; no frame, no
    /// metadata object and no text is kept or logged. `@unchecked Sendable` because its continuation is guarded by a
    /// lock (the delegate runs on the capture queue, `stream()` on the caller's).
    private final class QRMetadataReader: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: AsyncStream<String>.Continuation?

        /// A fresh stream (the newest code only), finishing the one before.
        func stream() -> AsyncStream<String> {
            let (stream, next) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
            let previous = lock.withLock {
                defer { continuation = next }
                return continuation
            }
            previous?.finish()
            return stream
        }

        func metadataOutput(
            _: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from _: AVCaptureConnection
        ) {
            let codes = metadataObjects.compactMap { object -> String? in
                guard object.type == .qr else { return nil }
                return (object as? AVMetadataMachineReadableCodeObject)?.stringValue
            }
            guard let code = codes.first else { return }
            let current = lock.withLock { continuation }
            current?.yield(code)
        }
    }

    /// The live preview: a view whose layer IS the `AVCaptureVideoPreviewLayer`, filling the viewfinder.
    private struct CameraPreviewLayer: UIViewRepresentable {
        let session: AVCaptureSession

        func makeUIView(context _: Context) -> PreviewView {
            let view = PreviewView()
            view.previewLayer.session = session
            view.previewLayer.videoGravity = .resizeAspectFill
            view.isUserInteractionEnabled = false
            return view
        }

        func updateUIView(_: PreviewView, context _: Context) {}

        final class PreviewView: UIView {
            override static var layerClass: AnyClass {
                AVCaptureVideoPreviewLayer.self
            }

            var previewLayer: AVCaptureVideoPreviewLayer {
                // `layerClass` above makes this cast always succeed.
                layer as? AVCaptureVideoPreviewLayer ?? AVCaptureVideoPreviewLayer()
            }
        }
    }

    private extension CameraPosition {
        var capturePosition: AVCaptureDevice.Position {
            self == .back ? .back : .front
        }
    }

    private extension CameraFlash {
        var captureFlashMode: AVCaptureDevice.FlashMode {
            switch self {
            case .auto: .auto
            case .on: .on
            case .off: .off
            }
        }
    }
#endif
