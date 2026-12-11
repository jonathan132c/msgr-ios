import MsgrChatsFeature
import Observation
import SwiftUI

/// The registered shell's navigation state, ONE instance shared by both layouts (MSGR-32.1-IOS).
///
/// A horizontal size-class change (an iPad entering Split View, an iPhone Duo folding or unfolding) is a trait change,
/// not a relaunch: `AdaptiveShellView` swaps the compact `MainTabView` for the regular `SplitShellView` and back, and
/// both read and write THIS object, so the same destination, the same open conversation and the same draft are shown
/// after the flip. `ShellView` holds it in `@State`, so it outlives each layout's view tree and `MainTabView`'s
/// `.id(visibleTabs)` rebuild (MSGR-23.3-IOS).
///
/// Invariants:
/// - `selection` is always one of the visible destinations: `repairSelection(visible:)` applies the tab bar's own
///   `MsgrTab.repairedSelection` rule, so the tabs and the sidebar list the same destinations.
/// - `openConversationID` is the conversation whose screen is on screen. During a flip the new layout's screen can
///   appear before the old one disappears, so appearances are counted per conversation, never a single slot.
/// - `drafts` is an in-memory session mirror of each open conversation screen's composer, never persisted here: the
///   store (`MessageStore.setDraft`, written by the screen's own `stop()`) stays the only persisted copy. A new screen
///   of the same conversation starts from the mirror (`ConversationModel.restoreSessionDraft`); a conversation that
///   leaves `chatPath` (Back, a share pass, a notification route) drops its entry, so the store is the truth again.
/// - MSGR-32.12-IOS: the regular layout's Chats split view reads the SAME `chatPath` (ShellState+Split): its open
///   conversation is the path's last `.conversation`, its chat list column's own stack is the other routes. Choosing
///   another chat there replaces only the conversation, so the old one leaves the path and its mirrored draft is
///   dropped here the same way — its screen's `stop()` has already written the truth to the store, which the next
///   screen of that chat starts from. `chatInfoConversationID` is the chat whose info screen the column shows (the
///   Chat info switch) and always names a conversation that is still open; `chatsSheet` is the New folder / New
///   message sheet the split view presents.
@MainActor @Observable
final class ShellState {
    /// The selected destination (tab or sidebar row); Chats at launch.
    var selection: MsgrTab = .chats
    /// The Chats destination's navigation path (conversation, Message requests, Chat folders).
    var chatPath: [ChatsRoute] = [] {
        didSet { dropClosedDrafts() }
    }

    /// The Settings destination's navigation path.
    var settingsPath: [SettingsRoute] = []
    /// The regular layout's Settings split (MSGR-32.7-IOS): the page selected in the list column, Privacy first.
    /// Separate from `settingsPath` (the compact stack), so a flip keeps the Settings destination but not a screen
    /// pushed on the other layout.
    var settingsPage: SettingsPage = .privacy
    /// The screens pushed inside the Settings split's detail column (Privacy's Username, Default timer, ...).
    var settingsDetailPath: [SettingsRoute] = []
    /// The regular layout's columns: `.all` shows the sidebar, `.doubleColumn` hides it (Hide sidebar).
    var columnVisibility: NavigationSplitViewVisibility = .all
    /// The chat whose info screen the regular layout's conversation column shows, if any (MSGR-32.12-IOS).
    var chatInfoConversationID: String?
    /// The sheet the regular layout's Chats split view presents over the chat list column (MSGR-32.12-IOS).
    var chatsSheet: ChatListSheet?
    /// The open conversation screens' composer text, by conversation id (see the type's invariants).
    private(set) var drafts: [String: String] = [:]
    private var appearances: [String: Int] = [:]

    /// The conversation whose screen is currently on screen, if any.
    var openConversationID: String? {
        appearances.first { $0.value > 0 }?.key
    }

    /// The conversation the user is looking at: the Chats destination's top screen while it is on screen. The in-app
    /// banner never announces it (MSGR-19.2-IOS).
    var visibleConversationID: String? {
        guard selection == .chats, case let .conversation(id) = chatPath.last, id == openConversationID else {
            return nil
        }
        return id
    }

    /// Whether the regular layout shows its sidebar.
    var isSidebarVisible: Bool {
        columnVisibility != .doubleColumn && columnVisibility != .detailOnly
    }

    /// The sidebar toggle's label (design/msgr/iPadMain.dc.html `sidebarLabel`).
    var sidebarToggleLabel: String {
        isSidebarVisible ? "Hide sidebar" : "Show sidebar"
    }

    /// Hide sidebar collapses to the two-column layout; Show sidebar brings the three columns back.
    func toggleSidebar() {
        columnVisibility = isSidebarVisible ? .doubleColumn : .all
    }

    /// Keeps `selection` among `visible` (the Stories switch can remove the selected destination).
    func repairSelection(visible: [MsgrTab]) {
        selection = MsgrTab.repairedSelection(selection, visible: visible)
    }

    /// Opens `conversationID` on the Chats destination (a notification tap, a share, Go to chat).
    func openConversation(_ conversationID: String) {
        selection = .chats
        chatPath = [.conversation(conversationID)]
    }

    /// Shows the chat list on the Chats destination (the Inbox notification).
    func showChatList() {
        selection = .chats
        chatPath = []
    }

    /// Selects a page of the Settings split (MSGR-32.7-IOS); the detail starts at that page's own screen.
    func selectSettingsPage(_ page: SettingsPage) {
        settingsPage = page
        settingsDetailPath = []
    }

    /// "< Chats" in the Settings split: back to the Chats destination.
    func leaveSettings() {
        selection = .chats
    }

    /// The sidebar's "You" row: Settings, on the Profile screen in both layouts.
    func openProfile() {
        selection = .settings
        settingsPath = [.profile]
        settingsPage = .profile
        settingsDetailPath = []
    }

    /// A conversation screen appeared (`true`) or disappeared (`false`).
    func conversationVisibility(_ conversationID: String, visible: Bool) {
        let count = (appearances[conversationID] ?? 0) + (visible ? 1 : -1)
        appearances[conversationID] = count > 0 ? count : nil
    }

    /// Mirrors an open conversation screen's composer (never persisted here).
    func recordDraft(_ text: String, conversationID: String) {
        guard isOpenInPath(conversationID) else { return }
        drafts[conversationID] = text.isEmpty ? nil : text
    }

    /// The composer text a new screen of `conversationID` starts from, if one is mirrored.
    func draft(for conversationID: String) -> String? {
        drafts[conversationID]
    }

    func isOpenInPath(_ conversationID: String) -> Bool {
        chatPath.contains(.conversation(conversationID))
    }

    private func dropClosedDrafts() {
        let closed = drafts.keys.filter { !isOpenInPath($0) }
        for id in closed {
            drafts[id] = nil
        }
        // MSGR-32.12-IOS: a closed chat has no info screen.
        if let info = chatInfoConversationID, !isOpenInPath(info) {
            chatInfoConversationID = nil
        }
    }
}
