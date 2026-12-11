import SwiftUI

/// Keeps the iPad column's Chat info switch (`ConversationChrome.chatInfo`) and the conversation's pushed info screen
/// (the contact profile, or Group info in a group) in step (MSGR-32.12-IOS):
/// - the switch turning on opens the screen (`open`, the same destination the header's name block opens), unless one
///   is already showing;
/// - the switch turning off closes it (`close`);
/// - the screen going away on its own — the user popped it with Back or the edge swipe — writes false back, so the next
///   tap on Chat info turns it on again instead of reading as a no-op.
///
/// With no switch (the compact screen, or a column without one) it does nothing at all.
struct ConversationChatInfoSync: ViewModifier {
    let chatInfo: Binding<Bool>?
    let isShowingInfo: Bool
    let open: () -> Void
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: chatInfo?.wrappedValue ?? false) { _, wanted in
                if wanted, !isShowingInfo {
                    open()
                } else if !wanted, isShowingInfo {
                    close()
                }
            }
            .onChange(of: isShowingInfo) { _, showing in
                if !showing, chatInfo?.wrappedValue == true {
                    chatInfo?.wrappedValue = false
                }
            }
    }
}
