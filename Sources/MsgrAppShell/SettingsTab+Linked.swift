import MsgrSettingsFeature
import SwiftUI

/// MSGR-32.15-IOS: one pushed Secure backups screen on a linked device — the phone's status, read-only. Its model is
/// built once per push from `PhoneBackupStatus.unknown` (a linked device is never told the phone's backup state) and
/// holds no enrolling, pasteboard, printer, runner or restorer, so nothing here can set up or restore a recovery key.
/// Bars hidden like every pushed settings screen, Back pops it.
struct LinkedBackupStatusScreen: View {
    @State private var model = LinkedBackupStatusModel(status: .unknown)
    private let onBack: @MainActor () -> Void

    init(onBack: @escaping @MainActor () -> Void) {
        self.onBack = onBack
    }

    var body: some View {
        LinkedBackupStatusView(model: model, onBack: onBack)
            .pushedEdgeToEdge()
    }
}
