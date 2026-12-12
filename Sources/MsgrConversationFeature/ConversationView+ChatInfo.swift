import SwiftUI

/// Keeps the iPad column's Chat info switch (`ConversationChrome.chatInfo`) and the conversation's pushed info screen
/// (the contact profile, or Group info in a group) in step (MSGR-32.12-IOS):
/// - the switch turning on opens the screen (`open`, the same destination the header's name block opens), unless one
///   is already showing;
/// - the switch turning off closes it (`close`);
/// - the screen going away on its own — the user popped it with Back or the edge swipe — writes false back, so the next
///   tap on Chat info turns it on again instead of reading as a no-op.
///
/// - MSGR-32.5-IOS: a screen that APPEARS with the switch already on opens it too (`open`, once its first snapshot
///   has landed — `isReady`, so a group is not mistaken for a 1:1 chat — and one main-actor turn later, so the
///   freshly built navigation stack accepts the push). That is the inspector's size-class flip: the regular layout's
///   inspector is open, the window turns compact, the compact conversation is built with `chatInfo` still on and
///   pushes the info screen. A placement flip inside one screen needs no such rule: `ConversationView` hands the sync
///   the switch only for `.push`, so `inspector` -> `push` turns it from "no switch" to "on" (an ordinary change,
///   which opens) and `push` -> `inspector` back to "no switch" (off, which closes).
///
/// With no switch (the compact screen, or a column without one) it does nothing at all.
struct ConversationChatInfoSync: ViewModifier {
    let chatInfo: Binding<Bool>?
    let isShowingInfo: Bool
    /// Whether the conversation's first snapshot has landed: before it the header still reads as a 1:1 chat, so
    /// opening then would show the contact profile for a group. The on-appear open waits for it.
    let isReady: Bool
    let open: () -> Void
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isReady, initial: true) { _, ready in
                guard ready, chatInfo?.wrappedValue == true, !isShowingInfo else { return }
                let chatInfo = chatInfo
                Task { @MainActor in
                    if chatInfo?.wrappedValue == true {
                        open()
                    }
                }
            }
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
