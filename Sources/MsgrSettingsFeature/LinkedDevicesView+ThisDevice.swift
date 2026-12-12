import MsgrDesign
import SwiftUI

/// MSGR-32.8-IOS: the "Unlink this iPad" row of the Linked devices screen and its confirmation. Drawn only when the
/// model holds the seam the shell installs for a linked iPad (its account-mode gate decides, never the width).
struct LinkedDevicesThisDeviceRow: View {
    @Bindable var model: LinkedDevicesModel

    var body: some View {
        if model.offersUnlinkThisDevice {
            Button {
                model.requestUnlinkThisDevice()
            } label: {
                Text(LinkedDevicesPresenter.unlinkThisDeviceRow)
                    .font(LinkedDevicesStyle.font(LinkedDevicesStyle.buttonFace, LinkedDevicesStyle.buttonSize))
                    .foregroundStyle(LinkedDevicesStyle.failureForeground)
                    .frame(maxWidth: .infinity, minHeight: LinkedDevicesStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .disabled(model.isUnlinkingThisDevice)
            .accessibilityIdentifier("linked-devices-unlink-this-ipad")
            // On the row itself, so an iPad anchors the confirmation's popover to it.
            .modifier(LinkedDevicesThisDeviceDialog(model: model))
        }
    }
}

/// The confirmation `.confirmationDialog` of "Unlink this iPad": Unlink (destructive) and Cancel, which sends nothing.
struct LinkedDevicesThisDeviceDialog: ViewModifier {
    @Bindable var model: LinkedDevicesModel

    func body(content: Content) -> some View {
        content.confirmationDialog(
            LinkedDevicesPresenter.unlinkThisDeviceTitle,
            isPresented: $model.pendingUnlinkThisDevice,
            titleVisibility: .visible
        ) {
            Button(LinkedDevicesPresenter.unlinkThisDeviceConfirm, role: .destructive) {
                Task { await model.confirmUnlinkThisDevice() }
            }
            .accessibilityIdentifier("linked-devices-unlink-this-ipad-confirm")
            Button(LinkedDevicesPresenter.unlinkThisDeviceCancel, role: .cancel) {
                model.cancelUnlinkThisDevice()
            }
            .accessibilityIdentifier("msgr-alert-cancel")
        } message: {
            Text(LinkedDevicesPresenter.unlinkThisDeviceMessage)
        }
    }
}
