import SwiftUI

/// Lays the linked device's initial-sync cover over the adaptive root (MSGR-32.13-IOS). The root is covered from the
/// first frame until the completion check says otherwise (MSGR-11.255-IOS): while the store is being read
/// (`.checking`) an opaque, content-free cover hides it, while `.syncing` the overlay draws above everything beneath
/// it and takes every touch, and once `.complete` (or with no model) nothing is drawn.
struct InitialSyncHost: ViewModifier {
    let model: InitialSyncModel?

    func body(content: Content) -> some View {
        content.overlay {
            if let model {
                switch model.state {
                case .checking:
                    InitialSyncCheckingCover()
                case .syncing:
                    InitialSyncOverlayView(model: model)
                case .complete:
                    EmptyView()
                }
            }
        }
    }
}

/// The cover over the root while the store's completion marker is being read (MSGR-11.255-IOS): the overlay's opaque
/// fill, frame and hit area, with no text, spinner or announcement, so the uncovered split view is never drawn before
/// the check answers; a device that already imported shows a blank frame for the length of one read.
private struct InitialSyncCheckingCover: View {
    var body: some View {
        InitialSyncStyle.background
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("initial-sync-checking")
    }
}
