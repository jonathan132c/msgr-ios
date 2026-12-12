import SwiftUI

/// Lays the linked device's initial-sync overlay over the adaptive root (MSGR-32.13-IOS): while the model says
/// `.syncing`, the cover draws above everything beneath it, so it hides the split view and takes every touch.
struct InitialSyncHost: ViewModifier {
    let model: InitialSyncModel?

    func body(content: Content) -> some View {
        content.overlay {
            if let model, model.isSyncing {
                InitialSyncOverlayView(model: model)
            }
        }
    }
}
