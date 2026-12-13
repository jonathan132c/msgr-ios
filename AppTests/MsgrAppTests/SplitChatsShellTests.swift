@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrDesign
import XCTest

/// MSGR-32.12-IOS AC1 and AC7 at the literal regular width: the adaptive shell hosted in a `UIWindow` whose horizontal
/// size class is overridden to `.regular` (`SplitShellHarness`), over a seeded encrypted store. Each positional clause
/// MEASURES frames the production views recorded (`MsgrTestProbe.frames`), never mere existence, and each action runs
/// the exact closure the button holds (`MsgrTestProbe.activate`).
@MainActor
final class SplitChatsShellTests: XCTestCase {
    private var harness: SplitShellHarness?

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    private func started(accountMode: AccountMode? = nil) async throws -> SplitShellHarness {
        let harness = try SplitShellHarness(accountMode: accountMode)
        self.harness = harness
        await waitForProbe("the sidebar, the folder rows and the chat list are laid out") {
            MsgrTestProbe.frames["sidebar"] != nil
                && MsgrTestProbe.frames["sidebar-unread"] != nil
                && MsgrTestProbe.frames["split-chat-list-column"] != nil
                && MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
        }
        return harness
    }

    // MARK: - AC1

    func testRegularListsEveryFolderWithItsCountAndWorkRetitlesAndFiltersTheList() async throws {
        let harness = try await started()
        let identifiers = [
            "sidebar-all-chats", "sidebar-folder-Work", "sidebar-folder-Family", "sidebar-folder-Friends",
            "sidebar-unread",
        ]
        await waitForProbe("every folder row recorded its frame and count") {
            identifiers.allSatisfy { MsgrTestProbe.frames[$0] != nil && MsgrTestProbe.values[$0] != nil }
        }

        // (a) every folder is listed, (b) each with its count — measured inside the sidebar, in stored order.
        XCTAssertEqual(identifiers.map { MsgrTestProbe.values[$0] }, ["7", "3", "2", "1", "1"])
        let sidebar = try XCTUnwrap(MsgrTestProbe.frames["sidebar"])
        let frames = try identifiers.map { try XCTUnwrap(MsgrTestProbe.frames[$0], $0) }
        for (identifier, frame) in zip(identifiers, frames) {
            XCTAssertGreaterThanOrEqual(frame.height, 44, "\(identifier) is under the 44 pt target")
            XCTAssertTrue(sidebar.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(identifier) is outside the sidebar")
        }
        XCTAssertEqual(frames.map(\.minY), frames.map(\.minY).sorted(), "the folders are out of stored order")
        let settings = try XCTUnwrap(MsgrTestProbe.frames["sidebar-settings"])
        let newFolder = try XCTUnwrap(MsgrTestProbe.frames["sidebar-new-folder"])
        let first = try XCTUnwrap(frames.first)
        let last = try XCTUnwrap(frames.last)
        XCTAssertGreaterThanOrEqual(first.minY, settings.maxY - 0.5, "the folders sit under the four destinations")
        XCTAssertLessThanOrEqual(last.maxY, newFolder.minY + 0.5, "New folder is not below the last folder")
        XCTAssertEqual(MsgrTestProbe.values["chat-list-title"], "All chats")

        // (c) selecting Work retitles the list, (d) which then shows only Work's chats.
        XCTAssertTrue(MsgrTestProbe.activate("sidebar-folder-Work"))
        let workChats = try XCTUnwrap(ChatListFixture.splitFolderChatIDs["Work"])
        await waitForProbe("the list is retitled Work and filtered") {
            MsgrTestProbe.values["chat-list-title"] == "Work"
                && MsgrTestProbe.values["chat-list-rows"] == workChats.joined(separator: ",")
        }
        XCTAssertEqual(MsgrTestProbe.values["sidebar-folder-Work-selected"], "true")
        XCTAssertEqual(harness.state.selection, .chats)
        let others = ["dad", "family", "jonas-reyes", ChatListFixture.requestID]
        await waitForProbe("only Work's rows and no request banner are drawn") {
            others.allSatisfy { MsgrTestProbe.frames["chat-row-\($0)"] == nil }
                && MsgrTestProbe.frames["chats-message-request"] == nil
        }
        XCTAssertNil(MsgrTestProbe.frames["chats-message-request"], "the request banner shows on a folder's list")
    }

    // MARK: - AC7

    func testNewFolderRowOpensTheCreateFlow() async throws {
        let harness = try await started()
        XCTAssertNil(MsgrTestProbe.frames["chat-list-sheet-new-folder"])

        XCTAssertTrue(MsgrTestProbe.activate("sidebar-new-folder"))

        XCTAssertEqual(harness.state.chatsSheet, .newFolder)
        await waitForProbe("the existing New folder sheet is presented") {
            MsgrTestProbe.frames["chat-list-sheet-new-folder"] != nil
        }
        XCTAssertEqual(harness.chatList.folders.count, 3, "the row changed the folders before the sheet saved")
    }

    func testNewMessageButtonOpensTheNewMessageSheet() async throws {
        let harness = try await started()
        XCTAssertNil(MsgrTestProbe.frames["chat-list-sheet-new-message"])

        XCTAssertTrue(MsgrTestProbe.activate("chats-new-message"))

        XCTAssertEqual(harness.state.chatsSheet, .newMessage)
        await waitForProbe("the existing New message sheet is presented") {
            MsgrTestProbe.frames["chat-list-sheet-new-message"] != nil
        }
    }

    /// MSGR-32.6-IOS AC3 (the hosted half): at the regular trait the sheet is the form sheet, and picking Mara in it
    /// dismisses the sheet (`chatsSheet` cleared) and selects her chat — the `.id`-keyed conversation column's key.
    func testPickingAContactInNewMessageSelectsItsChat() async throws {
        let harness = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chats-new-message"))
        await waitForProbe("the form sheet lists Mara") {
            MsgrTestProbe.actions["new-message-contact-mara-okafor"] != nil
        }
        XCTAssertEqual(harness.state.chatsSheet, .newMessage)
        XCTAssertNil(harness.state.selectedConversationID)

        XCTAssertTrue(MsgrTestProbe.activate("new-message-contact-mara-okafor"))

        XCTAssertNil(harness.state.chatsSheet, "the pick dismissed the sheet")
        XCTAssertEqual(harness.state.selectedConversationID, "mara-okafor")
    }

    /// MSGR-32.5-IOS replaced MSGR-32.12-IOS's push at this width (1180 pt): Chat info is the 360 pt inspector.
    func testChatInfoOpensTheContactInspector() async throws {
        let harness = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-mara-okafor"))
        await waitForProbe("Mara's header is drawn") { MsgrTestProbe.actions["conversation-chat-info"] != nil }

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        XCTAssertEqual(harness.state.chatInfoConversationID, "mara-okafor")
        await waitForProbe("the contact inspector is drawn beside the chat") {
            MsgrTestProbe.values["conversation-info-screen"] == "inspector-contact"
                && MsgrTestProbe.frames["conversation-inspector"] != nil
        }
        // The chat list column was not navigated: it keeps its rows and sits left of the conversation column.
        let list = try XCTUnwrap(MsgrTestProbe.frames["split-chat-list-column"])
        let conversation = try XCTUnwrap(MsgrTestProbe.frames["split-conversation-column"])
        let inspector = try XCTUnwrap(MsgrTestProbe.frames["conversation-inspector"])
        XCTAssertGreaterThanOrEqual(conversation.minX, list.maxX - 0.5)
        XCTAssertEqual(inspector.width, 360, accuracy: 0.5)
        XCTAssertEqual(list.width, 320, accuracy: 0.5)
        XCTAssertNotNil(MsgrTestProbe.frames["chat-row-mara-okafor"], "the info replaced the chat list")
        XCTAssertEqual(harness.state.chatsColumnPath, [], "the info was pushed onto the chat list column")
    }

    func testChatInfoOnAGroupOpensTheGroupInspectorInTheConversationColumn() async throws {
        let harness = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-tenants-union"))
        await waitForProbe("the group's header is drawn") {
            MsgrTestProbe.actions["conversation-chat-info"] != nil
                && MsgrTestProbe.values["conversation-title"] == "Tenants Union"
        }

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        XCTAssertEqual(harness.state.chatInfoConversationID, "tenants-union")
        await waitForProbe("the group inspector is drawn") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.values["conversation-info-screen"] == "inspector-group"
        }
        let list = try XCTUnwrap(MsgrTestProbe.frames["split-chat-list-column"])
        let info = try XCTUnwrap(MsgrTestProbe.frames["conversation-inspector"])
        XCTAssertGreaterThanOrEqual(info.minX, list.maxX - 0.5, "the inspector opened inside the chat list column")
        XCTAssertNil(MsgrTestProbe.frames["group-info-screen"], "the info was pushed, not drawn beside the chat")
    }

    func testLinkedFooterAppearsOnlyOnALinkedPad() async throws {
        // A linked iPad: the footer is inside the sidebar, below New folder and pinned in its lower half.
        _ = try await started(accountMode: .pad)
        await waitForProbe("the footer is drawn") { MsgrTestProbe.frames["sidebar-linked-footer"] != nil }
        let sidebar = try XCTUnwrap(MsgrTestProbe.frames["sidebar"])
        let footer = try XCTUnwrap(MsgrTestProbe.frames["sidebar-linked-footer"])
        let newFolder = try XCTUnwrap(MsgrTestProbe.frames["sidebar-new-folder"])
        XCTAssertTrue(sidebar.insetBy(dx: -0.5, dy: -0.5).contains(footer), "the footer is outside the sidebar")
        XCTAssertGreaterThanOrEqual(footer.minY, newFolder.maxY - 0.5, "the footer is not below New folder")
        XCTAssertGreaterThan(footer.minY, sidebar.midY, "the footer is not pinned to the sidebar's bottom")
        harness?.tearDown()
        harness = nil

        // A phone's regular layout (an unfolded Duo): the sidebar is fully laid out, and no footer was recorded.
        _ = try await started(accountMode: .phone)
        XCTAssertNotNil(MsgrTestProbe.frames["sidebar-new-folder"] ?? MsgrTestProbe.frames["sidebar-unread"])
        XCTAssertNil(MsgrTestProbe.frames["sidebar-linked-footer"], "a phone's sidebar drew the linked-device footer")
    }
}
