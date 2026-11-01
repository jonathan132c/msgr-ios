import SwiftUI

/// MSGR-7.6-IOS: the "Transfer message history?" decision raised once a linked device appeared — Transfer history,
/// Start fresh or Cancel (system dialog buttons, each at least 44 pt). Static copy from `LinkedDevicesPresenter`; the
/// dialog shows nothing about the device or the history.
struct LinkedDevicesHistoryDecision: ViewModifier {
    @Bindable var model: LinkedDevicesModel

    func body(content: Content) -> some View {
        content.confirmationDialog(
            LinkedDevicesPresenter.historyTitle,
            isPresented: presented,
            titleVisibility: .visible,
            presenting: model.pendingHistoryDevice
        ) { device in
            // The dismissal hides the dialog before these tasks run, so the device travels with them.
            Button(LinkedDevicesPresenter.historyTransferButton) {
                Task { await model.decideHistory(.transfer, for: device) }
            }
            .accessibilityIdentifier("linked-devices-history-transfer")
            Button(LinkedDevicesPresenter.historyStartFreshButton) {
                Task { await model.decideHistory(.startFresh, for: device) }
            }
            .accessibilityIdentifier("linked-devices-history-start-fresh")
            // No accessibility identifier: iOS 26 draws the dialog without this cancel-role button, so UI tests
            // cancel through `XCUIApplication.cancelDialog()` (the "Cancel" label, or a tap outside the sheet).
            Button(LinkedDevicesPresenter.historyCancelButton, role: .cancel) { model.cancelHistoryTransfer() }
        } message: { _ in
            Text(LinkedDevicesPresenter.historyMessage)
        }
    }

    private var presented: Binding<Bool> {
        let model = model
        return Binding(
            get: { model.pendingHistoryDevice != nil },
            set: { isPresented in
                if !isPresented {
                    model.dismissHistoryDecision()
                }
            }
        )
    }
}
