/// The iPad info inspector over the shared `ShellState` (MSGR-32.5-IOS, design/msgr/iPadGroupInfo.dc.html). It adds
/// no second source of truth: the inspector is open exactly while `chatInfoConversationID` (the Chat info switch)
/// names the open conversation, and whether it is laid out as an inspector or pushed as a screen is decided from the
/// width alone (`SidebarStyle.columns`). Opening it never touches `columnVisibility`, so closing it brings back the
/// sidebar the user had.
extension ShellState {
    /// Whether the Chats destination's open conversation has its Chat info on.
    var isChatInfoOpen: Bool {
        guard selection == .chats, let open = selectedConversationID else { return false }
        return chatInfoConversationID == open
    }

    /// The sidebar toggle's label: while the inspector has closed the sidebar the button brings it back ("Show
    /// sidebar", as the artboard's chat list header reads), otherwise `sidebarToggleLabel`.
    func sidebarToggleLabel(inspectorShown: Bool) -> String {
        inspectorShown ? "Show sidebar" : sidebarToggleLabel
    }

    /// The toggle: with the inspector shown it closes the inspector and shows the sidebar; otherwise it is
    /// `toggleSidebar()`.
    func toggleSidebar(inspectorShown: Bool) {
        guard inspectorShown else {
            toggleSidebar()
            return
        }
        chatInfoConversationID = nil
        columnVisibility = .all
    }
}
