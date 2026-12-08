@testable import MsgrAppShell
import SwiftUI
import XCTest

/// MSGR-32.1-IOS: the ONE shell state both layouts read — selection repair shared with the tab bar, the routes that
/// open a conversation, the open-conversation count across a flip's overlapping screens, the in-memory draft mirror
/// and the sidebar toggle.
@MainActor
final class ShellStateTests: XCTestCase {
    func testSelectionStartsOnChatsAndIsRepairedByTheTabBarsOwnRule() {
        let state = ShellState()
        XCTAssertEqual(state.selection, .chats)
        state.selection = .stories
        state.repairSelection(visible: MsgrTab.visible(storiesEnabled: false))
        XCTAssertEqual(state.selection, .chats, "a hidden Stories destination must not stay selected")
        state.selection = .settings
        state.repairSelection(visible: MsgrTab.visible(storiesEnabled: false))
        XCTAssertEqual(state.selection, .settings)
    }

    func testRoutesOpenAConversationOrTheChatListOnTheChatsDestination() {
        let state = ShellState()
        state.selection = .settings
        state.openConversation("mara")
        XCTAssertEqual(state.selection, .chats)
        XCTAssertEqual(state.chatPath, [.conversation("mara")])
        state.selection = .calls
        state.showChatList()
        XCTAssertEqual(state.selection, .chats)
        XCTAssertEqual(state.chatPath, [])
    }

    /// A flip can show the new layout's screen before the old one's disappears: the conversation stays open until
    /// the last of its screens has gone.
    func testOverlappingScreensOfOneConversationKeepItOpenUntilTheLastDisappears() {
        let state = ShellState()
        state.openConversation("mara")
        XCTAssertNil(state.visibleConversationID)
        state.conversationVisibility("mara", visible: true)
        XCTAssertEqual(state.visibleConversationID, "mara")
        state.conversationVisibility("mara", visible: true)
        state.conversationVisibility("mara", visible: false)
        XCTAssertEqual(state.openConversationID, "mara", "the old layout's screen closed the new one's conversation")
        XCTAssertEqual(state.visibleConversationID, "mara")
        state.conversationVisibility("mara", visible: false)
        XCTAssertNil(state.openConversationID)
        XCTAssertNil(state.visibleConversationID)
    }

    func testTheVisibleConversationIsOnlyTheChatsDestinationsTopScreen() {
        let state = ShellState()
        state.openConversation("mara")
        state.conversationVisibility("mara", visible: true)
        state.selection = .settings
        XCTAssertNil(state.visibleConversationID)
        state.selection = .chats
        state.chatPath.append(.requests)
        XCTAssertNil(state.visibleConversationID)
    }

    /// The mirror is byte-exact while the conversation is in the path, and dropped once it leaves, so the store's
    /// copy is the truth again after Back, a share pass or a route to another conversation.
    func testTheDraftMirrorHoldsExactTextOnlyWhileTheConversationIsOpen() {
        let state = ShellState()
        let typed = "See you at 7  — bring the notes \nand the keys "
        state.recordDraft(typed, conversationID: "mara")
        XCTAssertNil(state.draft(for: "mara"), "a conversation that is not open must not be mirrored")

        state.openConversation("mara")
        state.recordDraft(typed, conversationID: "mara")
        XCTAssertEqual(state.draft(for: "mara"), typed)
        state.chatPath.append(.requests)
        XCTAssertEqual(state.draft(for: "mara"), typed, "a push above the conversation keeps its draft")

        state.recordDraft("", conversationID: "mara")
        XCTAssertNil(state.draft(for: "mara"), "an emptied composer leaves nothing to carry over")
        state.recordDraft(typed, conversationID: "mara")
        state.openConversation("jonas")
        XCTAssertNil(state.draft(for: "mara"), "a closed conversation's mirror outlived it")
    }

    func testTheSidebarToggleHidesAndShowsTheSidebarWithItsLabel() {
        let state = ShellState()
        XCTAssertTrue(state.isSidebarVisible)
        XCTAssertEqual(state.sidebarToggleLabel, "Hide sidebar")
        state.toggleSidebar()
        XCTAssertEqual(state.columnVisibility, .doubleColumn)
        XCTAssertFalse(state.isSidebarVisible)
        XCTAssertEqual(state.sidebarToggleLabel, "Show sidebar")
        state.toggleSidebar()
        XCTAssertEqual(state.columnVisibility, .all)
    }

    func testSidebarRowsCarryStableIdentifiersAndTheDesignsValues() {
        XCTAssertEqual(MsgrTab.allCases.map(\.sidebarIdentifier), [
            "sidebar-chats", "sidebar-calls", "sidebar-stories", "sidebar-settings",
        ])
        XCTAssertEqual(SidebarStyle.width, 248)
        XCTAssertEqual(SidebarStyle.padding, EdgeInsets(top: 8, leading: 12, bottom: 20, trailing: 12))
        XCTAssertEqual(SidebarStyle.borderWidth, 1)
        XCTAssertGreaterThanOrEqual(SidebarStyle.rowHeight, 44)
        XCTAssertGreaterThanOrEqual(SidebarStyle.toggleSize, 44)
        XCTAssertEqual(SidebarStyle.profileTitle, "You")
        XCTAssertEqual(SidebarStyle.profileSubtitle, "Profile and username")
    }
}
