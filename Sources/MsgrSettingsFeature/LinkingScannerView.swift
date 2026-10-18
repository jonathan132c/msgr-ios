#if os(iOS)
    import AVFoundation
    import MsgrDesign
    import SwiftUI
    import UIKit

    /// Link new device's QR scanner (MSGR-7.3-IOS, iOS only): the back camera through `AVCaptureSession` and an
    /// `AVCaptureMetadataOutput` limited to `.qr`. It reports the FIRST code's text once (`onScan`), stops the session,
    /// and never keeps or logs a frame. Camera access denied (or restricted, or the simulator) shows a message instead.
    /// The presenter registers it as the sensitive `.deviceLinking` screen.
    ///
    /// A parallel of MsgrConversationFeature's Safety number scanner: MsgrSettingsFeature cannot import that module,
    /// and
    /// the two screens share no state.
    struct LinkingScannerView: View {
        let onScan: @MainActor (String) -> Void
        let onCancel: @MainActor () -> Void
        @State private var cameraDenied = false

        var body: some View {
            ZStack {
                LinkedDevicesStyle.screenBackground.ignoresSafeArea()
                if cameraDenied {
                    Text(LinkedDevicesPresenter.cameraDeniedText)
                        .font(LinkedDevicesStyle.font(LinkedDevicesStyle.noticeFace, LinkedDevicesStyle.countSize))
                        .foregroundStyle(LinkedDevicesStyle.nameForeground)
                        .multilineTextAlignment(.center)
                        .padding(LinkedDevicesStyle.screenPadding)
                        .accessibilityIdentifier("linking-camera-denied")
                } else {
                    LinkingCaptureView(onScan: onScan, onUnavailable: { cameraDenied = true })
                        .ignoresSafeArea()
                    RoundedRectangle(cornerRadius: LinkedDevicesStyle.viewfinderCornerRadius, style: .continuous)
                        .stroke(LinkedDevicesStyle.viewfinderBorder, lineWidth: LinkedDevicesStyle.viewfinderLineWidth)
                        .frame(width: LinkedDevicesStyle.viewfinderSize, height: LinkedDevicesStyle.viewfinderSize)
                        .accessibilityHidden(true)
                }
                VStack {
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .font(LinkedDevicesStyle.font(LinkedDevicesStyle.buttonFace, LinkedDevicesStyle.buttonSize))
                        .foregroundStyle(LinkedDevicesStyle.cancelText)
                        .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget)
                        .background(
                            LinkedDevicesStyle.cancelFill,
                            in: RoundedRectangle(
                                cornerRadius: LinkedDevicesStyle.buttonCornerRadius,
                                style: .continuous
                            )
                        )
                        .padding(LinkedDevicesStyle.screenPadding)
                        .accessibilityIdentifier("linking-scan-cancel")
                }
            }
        }
    }

    /// The camera preview and metadata output, as a UIKit controller.
    private struct LinkingCaptureView: UIViewControllerRepresentable {
        let onScan: @MainActor (String) -> Void
        let onUnavailable: @MainActor () -> Void

        func makeUIViewController(context _: Context) -> LinkingCaptureController {
            LinkingCaptureController(onScan: onScan, onUnavailable: onUnavailable)
        }

        func updateUIViewController(_: LinkingCaptureController, context _: Context) {}
    }

    /// The capture session's owner. `@unchecked Sendable` because `AVCaptureSession` is documented thread-safe for
    /// `startRunning` / `stopRunning`, which are the only calls made off the main actor, on one serial queue.
    private final class LinkingCaptureSession: @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "msgr.settings.linking-scanner")

        func start() {
            queue.async { [session] in session.startRunning() }
        }

        func stop() {
            queue.async { [session] in session.stopRunning() }
        }
    }

    final class LinkingCaptureController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let onScan: @MainActor (String) -> Void
        private let onUnavailable: @MainActor () -> Void
        private let capture = LinkingCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var reported = false

        init(onScan: @escaping @MainActor (String) -> Void, onUnavailable: @escaping @MainActor () -> Void) {
            self.onScan = onScan
            self.onUnavailable = onUnavailable
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("LinkingCaptureController is created in code only")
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
