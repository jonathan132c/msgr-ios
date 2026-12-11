@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrStorage
import XCTest

/// MSGR-32.12-IOS: the Chats split view's reading of the ONE `ShellState.chatPath` — the open conversation is its last
/// `.conversation`, the chat list column's own stack is the rest — and the rules choosing a chat, the Chat info switch
/// and a sidebar folder apply to it. Each is pinned against the draft mirror rule MSGR-32.1-IOS set (a conversation
/// that leaves the path drops its mirror, so the store is the truth again).
@MainActor
final class ShellStateSplitTests: XCTestCase {
    func testTheSelectedConversationIsTheLastConversationInThePath() {
        let state = ShellState()
        XCTAssertNil(state.selectedConversationID)
        state.chatPath = [.requests, .conversation("request-unknown")]
        XCTAssertEqual(state.selectedConversationID, "request-unknown")
        state.chatPath = [.conversation("mara")]
        XCTAssertEqual(state.selectedConversationID, "mara")
    }

    func testSelectingAConversationOpensItOnChatsAndReplacesOnlyTheConversationTail() {
        let state = ShellState()
        state.selection = .calls
        state.chatPath = [.requests, .conversation("mara")]

        state.selectConversation("dad")

        XCTAssertEqual(state.selection, .chats)
        XCTAssertEqual(state.chatPath, [.requests, .conversation("dad")], "the request list stayed, the chat changed")
        XCTAssertEqual(state.selectedConversationID, "dad")
    }

    func testSelectingTheOpenConversationAgainChangesNothing() {
        let state = ShellState()
        state.selectConversation("mara")
        state.chatInfoConversationID = "mara"

        state.selectConversation("mara")

        XCTAssertEqual(state.chatPath, [.conversation("mara")])
        XCTAssertEqual(state.chatInfoConversationID, "mara", "re-selecting the open chat must not close its info")
    }

    /// AC2's state half: switching A to B drops A's session mirror (A's screen has already written its draft to the
    /// store through `stop()`), and B's own text is mirrored from then on.
    func testSwitchingChatsDropsTheOldChatsMirrorAndKeepsTheNewOnes() {
        let state = ShellState()
        state.selectConversation("a")
        state.recordDraft("hello", conversationID: "a")
        XCTAssertEqual(state.draft(for: "a"), "hello")

        state.selectConversation("b")

        XCTAssertNil(state.draft(for: "a"), "the mirror of a chat that left the path outlived it")
        state.recordDraft("bye", conversationID: "b")
        XCTAssertEqual(state.draft(for: "b"), "bye")
        state.selectConversation("a")
        XCTAssertNil(state.draft(for: "b"))
        XCTAssertNil(state.draft(for: "a"), "A restarts from the store, never from a stale mirror")
    }

    func testTheVisibleConversationFollowsTheSelectedChat() {
        let state = ShellState()
        state.selectConversation("mara")
        state.conversationVisibility("mara", visible: true)
        XCTAssertEqual(state.visibleConversationID, "mara")

        state.selectConversation("dad")
        XCTAssertNil(state.visibleConversationID, "dad's screen has not appeared yet")
        state.conversationVisibility("mara", visible: false)
        state.conversationVisibility("dad", visible: true)
        XCTAssertEqual(state.visibleConversationID, "dad")
    }

    func testTheColumnPathHoldsTheOtherRoutesAndKeepsTheConversationWhenItChanges() {
        let state = ShellState()
        state.chatPath = [.requests, .conversation("mara")]
        XCTAssertEqual(state.chatsColumnPath, [.requests])

        state.chatsColumnPath = []
        XCTAssertEqual(state.chatPath, [.conversation("mara")], "popping the request list closed the chat")

        state.chatsColumnPath = [.folders]
        XCTAssertEqual(state.chatPath, [.folders, .conversation("mara")], "the conversation stays the path's tail")
        state.chatsColumnPath.append(.requests)
        XCTAssertEqual(state.chatPath, [.folders, .requests, .conversation("mara")])
    }

    func testTheColumnPathNeverHoldsAConversation() {
        let state = ShellState()
        state.chatPath = [.conversation("a"), .requests]
        XCTAssertEqual(state.chatsColumnPath, [.requests])
        state.chatsColumnPath = [.conversation("sneaky"), .requests]
        XCTAssertEqual(state.chatPath, [.requests, .conversation("a")], "a conversation was pushed into the column")
    }

    func testClosingTheConversationLeavesTheColumnPathAndDropsItsMirrorAndInfo() {
        let state = ShellState()
        state.chatPath = [.requests, .conversation("mara")]
        state.recordDraft("hi", conversationID: "mara")
        state.chatInfoConversationID = "mara"

        state.closeConversation()

        XCTAssertEqual(state.chatPath, [.requests])
        XCTAssertNil(state.selectedConversationID)
        XCTAssertNil(state.draft(for: "mara"))
        XCTAssertNil(state.chatInfoConversationID)
    }

    func testChatInfoToggleOpensAndClosesAndNamesOnlyOneChat() {
        let state = ShellState()
        state.selectConversation("mara")
        state.toggleChatInfo("mara")
        XCTAssertEqual(state.chatInfoConversationID, "mara")
        state.toggleChatInfo("mara")
        XCTAssertNil(state.chatInfoConversationID)
    }

    func testChatInfoIsClearedWhenAnotherChatIsSelected() {
        let state = ShellState()
        state.selectConversation("mara")
        state.toggleChatInfo("mara")

        state.selectConversation("dad")

        XCTAssertNil(state.chatInfoConversationID, "Mara's info stayed open over Dad's chat")
    }

    func testChatInfoIsClearedWhenItsConversationLeavesThePathByAnyRoute() {
        let state = ShellState()
        state.selectConversation("mara")
        state.chatInfoConversationID = "mara"

        state.openConversation("jonas")

        XCTAssertNil(state.chatInfoConversationID)
    }

    func testSelectingAFolderShowsChatsPopsTheColumnAndSetsTheFilter() {
        let state = ShellState()
        state.selection = .settings
        state.chatPath = [.requests, .conversation("mara")]
        let chatList = ChatListModel(makeStore: { () throws(MsgrStorageError) -> ConversationStore in
            throw .couldNotOpenDatabase
        })

        state.selectFolder(.folder("work"), in: chatList)

        XCTAssertEqual(state.selection, .chats)
        XCTAssertEqual(state.chatPath, [.conversation("mara")], "the request list popped, the open chat stayed")
        XCTAssertEqual(chatList.filter, .folder("work"))
        state.selectFolder(.unread, in: chatList)
        XCTAssertEqual(chatList.filter, .unread)
    }

    func testSelectingAFolderWithoutAChatListStillShowsChats() {
        let state = ShellState()
        state.selection = .calls
        state.selectFolder(.all, in: nil)
        XCTAssertEqual(state.selection, .chats)
    }

    func testChatsSheetStartsClosed() {
        let state = ShellState()
        XCTAssertNil(state.chatsSheet)
        state.chatsSheet = .newFolder
        XCTAssertEqual(state.chatsSheet, .newFolder)
    }
}
