import MsgrDesign
import SwiftUI

/// "Syncing with your phone" (MSGR-32.13-IOS): the full-screen cover a newly linked device shows over its whole
/// adaptive root (the split view included) until the importer's completion marker exists. It blocks every touch
/// beneath it (an opaque fill, `.isModal`) and is the sensitive `.chatList` screen, since it sits over the chat list.
/// Every visual value goes through `InitialSyncStyle`.
struct InitialSyncOverlayView: View {
    let model: InitialSyncModel

    var body: some View {
        VStack(spacing: InitialSyncStyle.spacing) {
            if !model.isStalled {
                ProgressView()
                    .tint(InitialSyncStyle.spinnerTint)
                    .accessibilityHidden(true)
            }
            MsgrScreenTitle(text: InitialSyncPresenter.title, identifier: "initial-sync-title")
            Text(model.isStalled ? InitialSyncPresenter.stalled : InitialSyncPresenter.progress(model.state))
                .font(InitialSyncStyle.progressFont)
                .foregroundStyle(InitialSyncStyle.progressInk)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("initial-sync-progress")
            if model.isStalled {
                TextActionButton(
                    title: InitialSyncPresenter.retry, identifier: "initial-sync-retry", isEnabled: true
                ) { model.retry() }
            }
        }
        .frame(maxWidth: InitialSyncStyle.maxWidth)
        .padding(.horizontal, InitialSyncStyle.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The cover itself (its frame, fill and hit area), not just its fill, spans the whole window: under the
        // status bar and home indicator too, so nothing beneath is reachable at the edges.
        .background(InitialSyncStyle.background)
        .contentShape(Rectangle())
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("initial-sync-overlay")
        .msgrSensitiveScreen(.chatList)
        .onAppear {
            AccessibilityNotification.Announcement(InitialSyncPresenter.announcement).post()
        }
        .onChange(of: model.isStalled) { _, stalled in
            if stalled {
                AccessibilityNotification.Announcement(InitialSyncPresenter.stalled).post()
            }
        }
    }
}
