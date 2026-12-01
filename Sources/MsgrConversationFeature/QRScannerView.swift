#if os(iOS)
    import MsgrDesign
    import SwiftUI

    /// The Verify screen's QR scanner (MSGR-2.7-IOS, iOS only): MsgrDesign's shared `QRCaptureView` (the back camera,
    /// QR-only, the FIRST code's text reported once, no frame kept or logged) inside this screen's chrome. Camera
    /// access denied (or restricted) shows a message instead of a crash; the simulator has no camera and shows the same
    /// message. Cancel dismisses it.
    struct QRScannerView: View {
        let onScan: @MainActor (String) -> Void
        let onCancel: @MainActor () -> Void
        @State private var cameraDenied = false
        @State private var cancelPressed = false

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
                        .buttonStyle(MsgrPressStyle(paintsLabel: false) { cancelPressed = $0 })
                        .frame(maxWidth: .infinity, minHeight: SafetyNumberStyle.minHitTarget)
                        .msgrPressFill(
                            SafetyNumberStyle.actionFill,
                            in: RoundedRectangle(
                                cornerRadius: SafetyNumberStyle.actionCornerRadius, style: .continuous
                            ),
                            isPressed: cancelPressed,
                            traceID: "safety-number-scan-cancel"
                        )
                        .padding(SafetyNumberStyle.screenPadding)
                        .accessibilityIdentifier("safety-number-scan-cancel")
                }
            }
        }
    }
#endif
