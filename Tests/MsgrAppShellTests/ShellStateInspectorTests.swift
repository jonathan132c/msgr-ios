@testable import MsgrAppShell
import XCTest

/// MSGR-32.5-IOS: the shell state behind the info inspector — it is open exactly while Chat info names the open
/// conversation on the Chats destination; the sidebar toggle reads "Show sidebar" and brings the sidebar back (closing
/// the inspector) while the inspector holds it closed; and opening the inspector never touches the sidebar's own state.
@MainActor
final class ShellStateInspectorTests: XCTestCase {
    func testChatInfoIsOpenOnlyForTheOpenConversationOnChats() {
        let state = ShellState()
        XCTAssertFalse(state.isChatInfoOpen)

        state.chatPath = [.conversation("tenants-union")]
        XCTAssertFalse(state.isChatInfoOpen, "info was open before anyone asked")

        state.toggleChatInfo("tenants-union")
        XCTAssertTrue(state.isChatInfoOpen)

        state.chatInfoConversationID = "someone-else"
        XCTAssertFalse(state.isChatInfoOpen, "another chat's info counted for the open one")

        state.chatInfoConversationID = "tenants-union"
        state.selection = .settings
        XCTAssertFalse(state.isChatInfoOpen, "the inspector stayed open off the Chats destination")
    }

    func testChoosingAnotherChatClosesTheInspector() {
        let state = ShellState()
        state.selectConversation("tenants-union")
        state.toggleChatInfo("tenants-union")
        XCTAssertTrue(state.isChatInfoOpen)

        state.selectConversation("dad")
        XCTAssertFalse(state.isChatInfoOpen)
        XCTAssertNil(state.chatInfoConversationID)
    }

    func testTheToggleReadsShowSidebarWhileTheInspectorHasClosedTheSidebar() {
        let state = ShellState()
        XCTAssertEqual(state.sidebarToggleLabel(inspectorShown: false), "Hide sidebar")
        XCTAssertEqual(state.sidebarToggleLabel(inspectorShown: true), "Show sidebar")
        state.toggleSidebar()
        XCTAssertEqual(state.sidebarToggleLabel(inspectorShown: false), "Show sidebar")
    }

    func testShowSidebarClosesTheInspectorAndBringsTheSidebarBack() {
        let state = ShellState()
        state.selectConversation("tenants-union")
        state.toggleChatInfo("tenants-union")
        let before = state.columnVisibility

        state.toggleSidebar(inspectorShown: true)

        XCTAssertNil(state.chatInfoConversationID)
        XCTAssertFalse(state.isChatInfoOpen)
        XCTAssertTrue(state.isSidebarVisible)
        XCTAssertEqual(state.selectedConversationID, "tenants-union", "the chat itself closed")
        XCTAssertEqual(before, state.columnVisibility)
    }

    func testWithTheInspectorNotShownTheToggleIsTheExistingOne() {
        let state = ShellState()
        XCTAssertTrue(state.isSidebarVisible)
        state.toggleSidebar(inspectorShown: false)
        XCTAssertFalse(state.isSidebarVisible)
        state.toggleSidebar(inspectorShown: false)
        XCTAssertTrue(state.isSidebarVisible)
    }

    func testOpeningTheInspectorNeverChangesTheSidebarsOwnState() {
        let state = ShellState()
        state.toggleSidebar()
        state.selectConversation("tenants-union")
        let hidden = state.columnVisibility

        state.toggleChatInfo("tenants-union")
        XCTAssertEqual(state.columnVisibility, hidden)
        state.toggleChatInfo("tenants-union")
        XCTAssertEqual(state.columnVisibility, hidden, "closing the inspector did not restore the user's own choice")
        XCTAssertFalse(state.isSidebarVisible)
    }
}
