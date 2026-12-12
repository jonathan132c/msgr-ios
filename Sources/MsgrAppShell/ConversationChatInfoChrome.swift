import MsgrConversationFeature
import SwiftUI

/// Gives a conversation screen that has no Chat info switch of its own one, bound to the shared
/// `ShellState.chatInfoConversationID` and always `.push` (MSGR-32.5-IOS). That is how the info survives a regular ->
/// compact flip: the inspector was open (the switch is on), the compact conversation is rebuilt with the switch still
/// on and pushes the existing Group info / contact profile; its Back pops it and turns the switch off, with the
/// conversation still shown. With the switch off (every normal compact launch) nothing changes.
///
/// A screen the regular layout's conversation column dressed already has its switch (`.inspector` or `.push`), which
/// this leaves exactly as it is; so does a screen with no `ShellState` in its environment.
struct ConversationChatInfoChrome: ViewModifier {
    let conversationID: String
    @Environment(ShellState.self) private var shell: ShellState?
    @Environment(\.conversationChrome) private var inherited

    func body(content: Content) -> some View {
        content.environment(\.conversationChrome, chrome)
    }

    private var chrome: ConversationChrome {
        guard inherited.chatInfo == nil, let shell else { return inherited }
        let conversationID = conversationID
        var chrome = inherited
        chrome.chatInfo = Binding(
            get: { shell.chatInfoConversationID == conversationID },
            set: { shell.chatInfoConversationID = $0 ? conversationID : nil }
        )
        chrome.infoPlacement = .push
        return chrome
    }
}
