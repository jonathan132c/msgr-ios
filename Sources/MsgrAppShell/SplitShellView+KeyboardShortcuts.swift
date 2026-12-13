import MsgrChatsFeature
import MsgrDesign
import SwiftUI

/// The Chats split view's four hardware-keyboard commands (MSGR-32.3-IOS): ⌘N New message, ⌘F Search, ⌘[ Previous chat,
/// ⌘] Next chat. Each is a real `Button` carrying `.keyboardShortcut`, so the system lists its title in the shortcut
/// overlay (hold ⌘), but it draws nothing: zero size, transparent, hidden from VoiceOver and from touches. The visible
/// New message button keeps its tap action, so ⌘N is registered once.
///
/// They sit in a `.background` of `SplitChatsColumns` — outside both navigation stacks, on the ancestor shared by the
/// chat list column and the conversation column — so a command fires whichever column holds the focus (typing in the
/// composer included). Keys, modifiers and titles are `ChatListKeyboardShortcut`'s, the only place they are spelled.
struct SplitChatsKeyboardShortcuts: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations
    /// Whether the open conversation is pushed in the chat list column's own stack (no conversation column, the
    /// MSGR-32.11-IOS fallback): ⌘F then closes it too, or the search field stays covered.
    let conversationInListColumn: Bool
    /// The chat list column's ⌘F counter: each increment focuses its search field.
    @Binding var searchFocusRequest: Int

    var body: some View {
        ZStack {
            ForEach(ChatListKeyboardShortcut.allCases, id: \.self) { command in
                let perform: @MainActor () -> Void = { run(command) }
                Button(command.title, action: perform)
                    .keyboardShortcut(command.shortcut)
                    .buttonStyle(MsgrPressStyle(paintsLabel: false))
                    .disabled(!isAvailable(command))
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .msgrTestAction(command.probeID, perform: perform)
            }
        }
    }

    private var rowIDs: [String] {
        destinations.chatList?.rows.map(\.id) ?? []
    }

    private func isAvailable(_ command: ChatListKeyboardShortcut) -> Bool {
        switch command {
        case .newMessage: destinations.chatList != nil
        case .search: true
        case .previousChat, .nextChat: !rowIDs.isEmpty
        }
    }

    private func run(_ command: ChatListKeyboardShortcut) {
        switch command {
        case .newMessage:
            state.chatsSheet = .newMessage
        case .search:
            // The search field lives in the list column's root: pop a Message requests list or Folders screen first,
            // and in the fallback the open conversation pushed over it (its `stop()` keeps the draft).
            if conversationInListColumn {
                state.chatPath = []
            } else {
                state.chatsColumnPath = []
            }
            searchFocusRequest += 1
        case .previousChat:
            selectAdjacent(step: -1)
        case .nextChat:
            selectAdjacent(step: 1)
        }
    }

    private func selectAdjacent(step: Int) {
        guard let target = ChatListNavigation.adjacent(to: state.selectedConversationID, in: rowIDs, step: step)
        else { return }
        state.selectConversation(target)
    }
}
