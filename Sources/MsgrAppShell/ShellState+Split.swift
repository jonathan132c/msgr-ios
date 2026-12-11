import MsgrChatsFeature

/// The regular layout's Chats split view over the shared `ShellState` (MSGR-32.12-IOS). It adds no second source of
/// truth: the chat list column, the conversation column and the compact `MainTabView` all read the ONE `chatPath`, so a
/// size-class flip keeps the open conversation, and `ShellRouting`'s `openConversation` / `showChatList` need no
/// change.
///
/// `chatPath` is read as two parts. The open conversation (`selectedConversationID`) is its last `.conversation`; the
/// rest — the Message requests list and the Chat folders screen — is the chat list column's own navigation stack
/// (`chatsColumnPath`). Writing either part keeps the other: choosing a chat never closes the request list, and popping
/// the request list never closes the chat.
extension ShellState {
    /// The conversation open in the conversation column: the last `.conversation` in `chatPath`, or nil.
    var selectedConversationID: String? {
        for route in chatPath.reversed() {
            if case let .conversation(id) = route {
                return id
            }
        }
        return nil
    }

    /// The chat list column's navigation path: every route of `chatPath` except conversations. Setting it replaces
    /// those routes and keeps the open conversation as the path's tail.
    var chatsColumnPath: [ChatsRoute] {
        get {
            chatPath.filter { !$0.isConversation }
        }
        set {
            chatPath = newValue.filter { !$0.isConversation } + conversationTail
        }
    }

    /// Opens `conversationID` in the conversation column and marks its row selected (a row tap, or New message's
    /// result). Only the conversation tail changes, so the previous chat leaves the path: its screen is torn down (its
    /// `stop()` persists the draft) and its session mirror and Chat info are dropped, as `dropClosedDrafts` does for
    /// any conversation that leaves the path. Choosing the open chat again changes nothing.
    func selectConversation(_ conversationID: String) {
        selection = .chats
        guard selectedConversationID != conversationID else { return }
        chatInfoConversationID = nil
        chatPath = chatsColumnPath + [.conversation(conversationID)]
    }

    /// Closes the conversation column's chat; the column shows its placeholder again.
    func closeConversation() {
        chatPath = chatsColumnPath
    }

    /// Turns `conversationID`'s Chat info on, or off when it is already the one showing (the header's Chat info).
    func toggleChatInfo(_ conversationID: String) {
        chatInfoConversationID = chatInfoConversationID == conversationID ? nil : conversationID
    }

    /// A sidebar folder row: shows Chats with `filter` selected, the chat list column back at its root (a Message
    /// requests list or Chat folders screen on top of it is popped; the open conversation stays).
    func selectFolder(_ filter: ChatFilter, in chatList: ChatListModel?) {
        selection = .chats
        chatsColumnPath = []
        chatList?.select(filter)
    }

    private var conversationTail: [ChatsRoute] {
        selectedConversationID.map { [.conversation($0)] } ?? []
    }
}

extension ChatsRoute {
    /// Whether the route is a conversation (the split view's conversation column), not a chat list column screen.
    var isConversation: Bool {
        if case .conversation = self {
            return true
        }
        return false
    }
}
