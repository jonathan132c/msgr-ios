#if os(iOS)
    import AVFoundation
    import MsgrDesign
    import SwiftUI
    import UIKit

    /// The Verify screen's QR scanner (MSGR-2.7-IOS, iOS only): the back camera through `AVCaptureSession` and an
    /// `AVCaptureMetadataOutput` limited to `.qr`. It reports the FIRST code's text once (`onScan`), stops the session,
    /// and never keeps or logs a frame. Camera access denied (or restricted) shows a message instead of a crash;
    /// the simulator has no camera and shows the same message. Cancel dismisses it.
    struct QRScannerView: View {
        let onScan: @MainActor (String) -> Void
        let onCancel: @MainActor () -> Void
        @State private var cameraDenied = false

        var body: some View {
            ZStack {
                SafetyNumberStyle.screenBackground.ignoresSafeArea()
                if cameraDenied {
                    Text(SafetyNumberPresenter.cameraDeniedText)
                        .font(SafetyNumberStyle.captionFont)
                        .foregroundStyle(SafetyNumberStyle.labelForeground)
                        .multilineTextAlignment(.center)
                        .padding(SafetyNumberStyle.screenPadding)
                        .accessibilityIdentifier("safety-number-camera-denied")
                } else {
                    QRCaptureView(onScan: onScan, onUnavailable: { cameraDenied = true })
                        .ignoresSafeArea()
                    RoundedRectangle(cornerRadius: SafetyNumberStyle.tileCornerRadius, style: .continuous)
                        .stroke(SafetyNumberStyle.viewfinderBorder, lineWidth: SafetyNumberStyle.viewfinderLineWidth)
                        .frame(width: SafetyNumberStyle.viewfinderSize, height: SafetyNumberStyle.viewfinderSize)
                        .accessibilityHidden(true)
                }
                VStack {
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .font(SafetyNumberStyle.labelFont)
                        .foregroundStyle(SafetyNumberStyle.actionForeground)
                        .frame(maxWidth: .infinity, minHeight: SafetyNumberStyle.minHitTarget)
                        .background(
                            SafetyNumberStyle.actionFill,
                            in: RoundedRectangle(cornerRadius: SafetyNumberStyle.actionCornerRadius, style: .continuous)
                        )
                        .padding(SafetyNumberStyle.screenPadding)
                        .accessibilityIdentifier("safety-number-scan-cancel")
                }
            }
        }
    }

    /// The camera preview and metadata output, as a UIKit controller.
    private struct QRCaptureView: UIViewControllerRepresentable {
        let onScan: @MainActor (String) -> Void
        let onUnavailable: @MainActor () -> Void

        func makeUIViewController(context _: Context) -> QRCaptureController {
            QRCaptureController(onScan: onScan, onUnavailable: onUnavailable)
        }

        func updateUIViewController(_: QRCaptureController, context _: Context) {}
    }

    /// The capture session's owner. `@unchecked Sendable` because `AVCaptureSession` is documented thread-safe for
    /// `startRunning` / `stopRunning`, which are the only calls made off the main actor, on one serial queue.
    private final class CaptureSession: @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "msgr.conversation.qr-scanner")

        func start() {
            queue.async { [session] in session.startRunning() }
        }

        func stop() {
            queue.async { [session] in session.stopRunning() }
        }
    }

    final class QRCaptureController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let onScan: @MainActor (String) -> Void
        private let onUnavailable: @MainActor () -> Void
        private let capture = CaptureSession()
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

        override func viewDidLoad() {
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

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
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

        nonisolated func metadataOutput(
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
