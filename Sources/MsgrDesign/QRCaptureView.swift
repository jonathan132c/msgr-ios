#if os(iOS)
    import AVFoundation
    import SwiftUI
    import UIKit

    /// The ONE camera QR reader behind every scanner screen (MSGR-11.37-IOS): Verify safety number's
    /// (MsgrConversationFeature, MSGR-2.7-IOS) and Link new device's (MsgrSettingsFeature, MSGR-7.3-IOS). It lives here
    /// because MsgrDesign is the only UI module both features link; neither may import the other.
    ///
    /// The back camera runs through `AVCaptureSession` and an `AVCaptureMetadataOutput` limited to `.qr`. It reports
    /// the FIRST code's text once (`onScan`), stops the session, and never keeps or logs a frame. Camera access denied
    /// or restricted, or no camera at all (the simulator), calls `onUnavailable` so the screen can show its message.
    /// Each screen draws its own chrome (background, viewfinder, Cancel) around it.
    public struct QRCaptureView: UIViewControllerRepresentable {
        private let onScan: @MainActor (String) -> Void
        private let onUnavailable: @MainActor () -> Void

        public init(
            onScan: @escaping @MainActor (String) -> Void,
            onUnavailable: @escaping @MainActor () -> Void
        ) {
            self.onScan = onScan
            self.onUnavailable = onUnavailable
        }

        public func makeUIViewController(context _: Context) -> QRCaptureController {
            QRCaptureController(onScan: onScan, onUnavailable: onUnavailable)
        }

        public func updateUIViewController(_: QRCaptureController, context _: Context) {}
    }

    /// The capture session's owner. `@unchecked Sendable` because `AVCaptureSession` is documented thread-safe for
    /// `startRunning` / `stopRunning`, which are the only calls made off the main actor, on one serial queue.
    private final class QRCaptureSession: @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "msgr.design.qr-capture")

        func start() {
            queue.async { [session] in session.startRunning() }
        }

        func stop() {
            queue.async { [session] in session.stopRunning() }
        }
    }

    /// The UIKit half of `QRCaptureView`: the preview layer and the metadata delegate. Created only by that view.
    public final class QRCaptureController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let onScan: @MainActor (String) -> Void
        private let onUnavailable: @MainActor () -> Void
        private let capture = QRCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var reported = false

        init(onScan: @escaping @MainActor (String) -> Void, onUnavailable: @escaping @MainActor () -> Void) {
            self.onScan = onScan
            self.onUnavailable = onUnavailable
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("QRCaptureController is created in code only")
        }

        override public func viewDidLoad() {
            super.viewDidLoad()
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configure()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    Task { @MainActor in
                        granted ? self?.configure() : self?.onUnavailable()
                    }
                }
            default:
                onUnavailable()
            }
        }

        override public func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override public func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            capture.stop()
        }

        /// Wires the back camera to a QR-only metadata output; no camera (the simulator) is "unavailable".
        private func configure() {
            let session = capture.session
            guard let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input)
            else {
                onUnavailable()
                return
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                onUnavailable()
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            capture.start()
        }

        public nonisolated func metadataOutput(
            _: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from _: AVCaptureConnection
        ) {
            let text = metadataObjects
                .compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
                .first
            guard let text else { return }
            // The delegate queue is `.main`.
            MainActor.assumeIsolated {
                guard !reported else { return }
                reported = true
                capture.stop()
                onScan(text)
            }
        }
    }
#endif
