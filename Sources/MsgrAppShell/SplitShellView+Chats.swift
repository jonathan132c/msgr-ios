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
///
/// MSGR-32.11-IOS: the conversation column is laid out only while `layout.showsDetail`; narrower (the unfolded iPhone
/// Duo with the sidebar shown) the chat list column takes `layout.contentWidth` and pushes the open conversation in its
/// own stack over the whole `chatPath`, as compact does.
struct SplitChatsColumns: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations
    let layout: SidebarStyle.Columns
    /// MSGR-32.5-IOS: whether the window is wide enough for the info inspector (`SidebarStyle.inspectorFits`). It
    /// decides how Chat info shows its info — the 360 pt inspector, or the MSGR-32.12-IOS push screen — and nothing
    /// else, so the placement is settled before Chat info is tapped.
    let inspectorFits: Bool
    /// ⌘F's counter (MSGR-32.3-IOS): the shortcut bumps it, the chat list column focuses its search field.
    @State private var searchFocusRequest = 0

    var body: some View {
        HStack(spacing: 0) {
            SplitChatListColumn(
                state: state, destinations: destinations, showsConversation: !layout.showsDetail,
                inspectorShown: layout.showsInspector, searchFocusRequest: searchFocusRequest
            )
            .frame(width: layout.contentWidth)
            #if DEBUG
                .adaptiveFrameProbe(.contentColumn)
            #endif
                .overlay(alignment: .trailing) {
                    if layout.showsDetail {
                        ColumnBorder()
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("split-chat-list-column")
                .msgrTestFrame("split-chat-list-column")
            if layout.showsDetail {
                SplitConversationColumn(state: state, destinations: destinations, inspectorFits: inspectorFits)
                #if DEBUG
                    .adaptiveFrameProbe(.detailColumn)
                #endif
            }
        }
        // MSGR-32.3-IOS: the hardware-keyboard commands, on the ancestor both columns share.
        .background {
            SplitChatsKeyboardShortcuts(
                state: state, destinations: destinations, conversationInListColumn: !layout.showsDetail,
                searchFocusRequest: $searchFocusRequest
            )
        }
    }
}

/// The chat list column: a navigation stack over `ShellState.chatsColumnPath` rooted at `ChatListColumnView`, so the
/// banner's Message requests list (and the Chat folders screen) push INSIDE this column while the conversation column
/// keeps its chat. The Hide / Show sidebar button sits in the header's leading slot. With no conversation column
/// (`showsConversation`, MSGR-32.11-IOS) the stack runs over the whole `chatPath`, so the open conversation pushes
/// here.
private struct SplitChatListColumn: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations
    let showsConversation: Bool
    /// MSGR-32.5-IOS: the info inspector closed the sidebar; the toggle then reads "Show sidebar" and closes it.
    let inspectorShown: Bool
    /// ⌘F's counter (MSGR-32.3-IOS), handed to `ChatListColumnView(searchFocusRequest:)`.
    let searchFocusRequest: Int

    var body: some View {
        NavigationStack(path: showsConversation ? $state.chatPath : $state.chatsColumnPath) {
            ChatListColumnView(
                model: destinations.chatList,
                selectedConversationID: state.selectedConversationID,
                onOpen: state.selectConversation,
                onOpenRequests: openRequests,
                onNewMessage: { state.chatsSheet = .newMessage },
                searchFocusRequest: searchFocusRequest,
                leading: { SidebarToggleButton(state: state, inspectorShown: inspectorShown) }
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
        case let .conversation(conversationID):
            // Beside a conversation column, conversations are never in this column's path (`chatsColumnPath`); without
            // one (MSGR-32.11-IOS) the open conversation pushes here, with its own Back.
            if showsConversation, let makeConversation = destinations.makeConversation {
                ConversationScreen(
                    conversationID: conversationID, makeModel: makeConversation, onBack: state.closeConversation,
                    onVisibility: state.conversationVisibility
                )
            }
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
    /// MSGR-32.5-IOS: Chat info shows as the 360 pt inspector when the window fits it, else as the pushed screen.
    let inspectorFits: Bool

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
                .environment(
                    \.conversationChrome,
                    .column(
                        chatInfo: chatInfoBinding(conversationID), infoPlacement: inspectorFits ? .inspector : .push
                    )
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("split-conversation-column")
                .msgrTestFrame("split-conversation-column")
            } else {
                Text(SidebarStyle.detailPlaceholder)
                    .foregroundStyle(MsgrColor.muted)
                    .accessibilityIdentifier("split-detail-placeholder")
                #if DEBUG
                    .adaptiveFrameProbe(.detailPlaceholder)
                #endif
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
