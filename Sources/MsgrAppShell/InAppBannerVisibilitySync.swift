import SwiftUI

/// Feeds the in-app banner the conversation the user is looking at (MSGR-19.2-IOS, moved out of `ShellRouting` by
/// MSGR-32.10-IOS): `ShellState.visibleConversationID` into `InAppBannerContext`, so the banner never announces the
/// chat on screen — the compact Chats stack's top conversation, or at regular width the chat open in the conversation
/// column (a banner already showing for it is dismissed). It does nothing without a banner model.
///
/// Applied once by `AdaptiveShellView`, outside the compact / regular switch and apart from the external routes, so the
/// rule holds in either layout and a hosted layout test (which turns the routes off) exercises the production code.
struct InAppBannerVisibilitySync: ViewModifier {
    @Bindable var state: ShellState
    let inAppBanner: InAppBannerModel?

    func body(content: Content) -> some View {
        content
            .onChange(of: state.visibleConversationID, initial: true) { _, id in
                guard let inAppBanner else { return }
                var context = inAppBanner.context
                context.visibleConversationID = id
                inAppBanner.updateContext(context)
            }
    }
}
