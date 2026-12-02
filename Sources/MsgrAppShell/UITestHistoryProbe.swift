#if DEBUG
    import MsgrDesign
    import MsgrSettingsFeature
    import SwiftUI

    /// DEBUG UI-test launches with the history fixture only (MSGR-7.6-IOS, `-msgr-ui-test-history fixture`):
    /// what HistoryTransferUITests drives that a simulator cannot. `ui-test-history-scan` hands the Linked
    /// devices model the fixture's linking code in place of the camera — through the same `scanned` entry the
    /// scanner calls, so "Link this device?" still comes first — and `ui-test-history-finish` releases the
    /// fixture's held history decision (`UITestHistoryGate`). Both are invisible; neither exists in Release.
    struct UITestHistoryProbeView: View {
        static let scanIdentifier = "ui-test-history-scan"
        static let finishIdentifier = "ui-test-history-finish"

        let model: LinkedDevicesModel

        var body: some View {
            HStack(spacing: 0) {
                Button {
                    model.scanned(UITestHistoryTransfer.scannedCode)
                } label: {
                    target
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel("Scan fixture linking code")
                .accessibilityIdentifier(Self.scanIdentifier)
                Button {
                    UITestHistoryGate.shared.release()
                } label: {
                    target
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel("Finish history transfer")
                .accessibilityIdentifier(Self.finishIdentifier)
            }
        }

        /// An invisible 44 pt tap target.
        private var target: some View {
            Color.clear
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
    }
#endif
