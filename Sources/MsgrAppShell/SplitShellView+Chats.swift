import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import SwiftUI

/// The Chats destination of the regular layout (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html, the "Chats split view"
/// artboard): the 340 pt chat list column and, beside it, the conversation column — both over the shared `ShellState`,
/// so the compact layout's `chatPath` is the same data (`ShellState+Split`).
///
/// Choosing a chat (a row tap, a request's row, New message's result) is `ShellState.selectConversation`: the
/// conversation column is keyed by the chat's id, so the old chat's screen is torn down — its `stop()` writes the
/// draft to the store, and the chat list's own observation shows "Draft: …" on its row while another chat is open —
/// and the new chat's screen starts from the store. No chat is opened by itself: opening one would mark it read, so
/// the column shows its placeholder until the user chooses.
struct SplitChatsColumns: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations

    var body: some View {
        HStack(spacing: 0) {
            SplitChatListColumn(state: state, destinations: destinations)
                .frame(width: SidebarStyle.contentColumnWidth)
                .overlay(alignment: .trailing) { ColumnBorder() }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("split-chat-list-column")
                .msgrTestFrame("split-chat-list-column")
            SplitConversationColumn(state: state, destinations: destinations)
        }
    }
}

/// The chat list column: a navigation stack over `ShellState.chatsColumnPath` rooted at `ChatListColumnView`, so the
/// banner's Message requests list (and the Chat folders screen) push INSIDE this column while the conversation column
/// keeps its chat. The Hide / Show sidebar button sits in the header's leading slot.
private struct SplitChatListColumn: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations

    var body: some View {
        NavigationStack(path: $state.chatsColumnPath) {
            ChatListColumnView(
                model: destinations.chatList,
                selectedConversationID: state.selectedConversationID,
                onOpen: state.selectConversation,
                onOpenRequests: openRequests,
                onNewMessage: { state.chatsSheet = .newMessage },
                leading: { SidebarToggleButton(state: state) }
            )
            .task { destinations.chatList?.start() }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
                .navigationDestination(for: ChatsRoute.self) { route in
                    destination(route)
                }
        }
    }

    @ViewBuilder
    private func destination(_ route: ChatsRoute) -> some View {
        switch route {
        case .requests:
            if let chatList = destinations.chatList {
                RequestsScreen(
                    makeModel: chatList.makeRequestsModel, onBack: { state.chatsColumnPath.removeLast() },
                    onOpen: state.selectConversation
                )
                .msgrTestFrame("message-requests-screen")
            }
        case .folders:
            if let chatList = destinations.chatList {
                FoldersScreen(model: chatList, onBack: { state.chatsColumnPath.removeLast() })
            }
        case .conversation:
            // Conversations are never in the column's own path (`chatsColumnPath`); they open in the next column.
            EmptyView()
        }
    }

    private func openRequests() {
        guard destinations.chatList != nil else { return }
        state.chatsColumnPath.append(.requests)
    }
}

/// The conversation column: the chosen chat's existing conversation screen at the column's full width, in its own
/// navigation stack (its header's name block and Chat info push the contact profile or Group info there), dressed as
/// `ConversationChrome.column` — no Back button, the artboard's header, 460 pt bubbles. Keyed by the conversation id,
/// so choosing another chat rebuilds the screen and its model; with no chat chosen it shows the placeholder
/// (`split-detail-placeholder`).
private struct SplitConversationColumn: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations

    var body: some View {
        Group {
            if let conversationID = state.selectedConversationID, let makeConversation = destinations.makeConversation {
                NavigationStack {
                    ConversationScreen(
                        conversationID: conversationID, makeModel: makeConversation, onBack: state.closeConversation,
                        onVisibility: state.conversationVisibility
                    )
                }
                .id(conversationID)
                .environment(\.conversationChrome, .column(chatInfo: chatInfoBinding(conversationID)))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("split-conversation-column")
                .msgrTestFrame("split-conversation-column")
            } else {
                Text("Select or start a new conversation")
                    .foregroundStyle(MsgrColor.muted)
                    .accessibilityIdentifier("split-detail-placeholder")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidebarStyle.columnBackground.ignoresSafeArea())
    }

    /// Chat info's switch for `conversationID`: on while the shell state names it.
    private func chatInfoBinding(_ conversationID: String) -> Binding<Bool> {
        Binding(
            get: { state.chatInfoConversationID == conversationID },
            set: { state.chatInfoConversationID = $0 ? conversationID : nil }
        )
    }
}
