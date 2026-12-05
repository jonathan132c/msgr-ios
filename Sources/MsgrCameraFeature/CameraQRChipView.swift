import MsgrDesign
import SwiftUI

/// The QR chip (MSGR-31.12-IOS): the camera's translucent dark chip — radius 15 pt, 44 pt tall, white 13 pt weight
/// 600 text (the ticket; design/msgr/Camera.dc.html does not draw it yet) — centred above the zoom pills.
///
/// A msgr code's chip is ONE button ("Link this desktop", "Add <name>", "Join <group>", "Verify safety number") whose
/// tap goes to the shell. Any other code shows its text and a Copy button only: the text itself is not a control,
/// so nothing here can open or follow it. The chip is announced when it appears ("QR code found: …").
///
/// MSGR-11.218-IOS: while the shell is still answering the chip's tap (`isOpening`: a lookup, a safety number
/// comparison) the button is disabled and shows a spinner in the chip's ink, its accessibility value "Opening" — a
/// tap that waits shows it is working instead of silently ignoring further taps.
struct CameraQRChipView: View {
    let chip: CameraQRChip
    let isOpening: Bool
    let onOpen: @MainActor (CameraQRChip) -> Void
    let onCopy: @MainActor (String) -> Void

    var body: some View {
        content
            .foregroundStyle(CameraStyle.qrChipInk)
            .accessibilityIdentifier("camera-qr-chip")
            .onAppear { announce(chip) }
            .onChange(of: chip) { _, current in announce(current) }
    }

    @ViewBuilder
    private var content: some View {
        if chip.opens {
            Button {
                onOpen(chip)
            } label: {
                HStack(spacing: CameraStyle.qrChipGap) {
                    label
                    if isOpening {
                        ProgressView()
                            .tint(CameraStyle.qrChipProgressTint)
                            .accessibilityIdentifier("camera-qr-chip-progress")
                    }
                }
                .padding(.horizontal, CameraStyle.qrChipPadding)
                .frame(minWidth: CameraStyle.minHitTarget, minHeight: CameraStyle.qrChipHeight)
                .cameraChip(shape)
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .disabled(isOpening)
            .accessibilityLabel(chip.label)
            .accessibilityValue(isOpening ? CameraPresenter.qrOpening : "")
        } else {
            HStack(spacing: CameraStyle.qrChipGap) {
                label
                    .accessibilityIdentifier("camera-qr-text")
                Button {
                    onCopy(chip.code)
                } label: {
                    Text(CameraPresenter.qrCopy)
                        .font(CameraStyle.qrChipFont)
                        .foregroundStyle(CameraStyle.pillInk(selected: true))
                        .padding(.horizontal, CameraStyle.zoomPillPadding)
                        .frame(minHeight: CameraStyle.pillHeight)
                        .cameraPressFill(CameraStyle.pillFill(selected: true), in: Capsule())
                        .frame(minWidth: CameraStyle.minHitTarget, minHeight: CameraStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityLabel(CameraPresenter.qrCopy)
                .accessibilityIdentifier("camera-qr-copy")
            }
            .padding(.leading, CameraStyle.qrChipPadding)
            .padding(.trailing, CameraStyle.zoomPadding)
            .frame(minHeight: CameraStyle.qrChipHeight)
            .background(CameraStyle.qrChipFill, in: shape)
            .background(.ultraThinMaterial, in: shape)
            .accessibilityElement(children: .contain)
        }
    }

    private var label: some View {
        Text(chip.label)
            .font(CameraStyle.qrChipFont)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CameraStyle.qrChipCornerRadius)
    }

    private func announce(_ chip: CameraQRChip) {
        AccessibilityNotification.Announcement(CameraPresenter.qrAnnouncement(chip)).post()
    }
}
