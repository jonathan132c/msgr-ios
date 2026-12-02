#if os(iOS)
    import MsgrDesign
    import SwiftUI

    /// Link new device's QR scanner (MSGR-7.3-IOS, iOS only): MsgrDesign's shared `QRCaptureView` (the back camera,
    /// QR-only, the FIRST code's text reported once, no frame kept or logged — the same reader the Safety number
    /// scanner uses, MSGR-11.37-IOS) inside this screen's chrome. Camera access denied (or restricted, or the
    /// simulator) shows a message instead. The presenter registers it as the sensitive `.deviceLinking` screen.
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
                    QRCaptureView(onScan: onScan, onUnavailable: { cameraDenied = true })
                        .ignoresSafeArea()
                    RoundedRectangle(cornerRadius: LinkedDevicesStyle.viewfinderCornerRadius, style: .continuous)
                        .stroke(LinkedDevicesStyle.viewfinderBorder, lineWidth: LinkedDevicesStyle.viewfinderLineWidth)
                        .frame(width: LinkedDevicesStyle.viewfinderSize, height: LinkedDevicesStyle.viewfinderSize)
                        .accessibilityHidden(true)
                }
                VStack {
                    Spacer()
                    // The frame, fill and content shape belong to the label, so the whole 44 pt pill is the tap area.
                    Button(action: onCancel) {
                        Text(LinkedDevicesPresenter.scanCancelButton)
                            .font(LinkedDevicesStyle.font(LinkedDevicesStyle.buttonFace, LinkedDevicesStyle.buttonSize))
                            .foregroundStyle(LinkedDevicesStyle.cancelText)
                            .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget)
                            .msgrPressFill(
                                LinkedDevicesStyle.cancelFill,
                                in: RoundedRectangle(
                                    cornerRadius: LinkedDevicesStyle.buttonCornerRadius,
                                    style: .continuous
                                )
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MsgrPressStyle(paintsLabel: false))
                    .padding(LinkedDevicesStyle.screenPadding)
                    .accessibilityIdentifier("linking-scan-cancel")
                }
            }
        }
    }
#endif
