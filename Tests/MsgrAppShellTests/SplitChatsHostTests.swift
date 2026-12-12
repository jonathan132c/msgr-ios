@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrDesign
import XCTest

/// MSGR-32.12-IOS AC2 and AC3 (plus the sidebar half of AC1) on the production views: `SplitShellView` hosted at the
/// artboard's size over a seeded encrypted store, real models, driven through the exact closures its buttons hold
/// (`MsgrTestProbe.activate`) and read back from what the views rendered (`MsgrTestProbe.values` / `frames`). Every
/// wait is on the effect's own signal — an observed model property or a probe change — and bounded.
@MainActor
final class SplitChatsHostTests: XCTestCase {
    private var host: SplitChatsHost?

    override func tearDown() async throws {
        host?.tearDown()
        host = nil
    }

    private func started() async throws -> SplitChatsHost {
        let host = try SplitChatsHost()
        self.host = host
        await waitForSplit("the split view lays out its columns and the seven rows") {
            MsgrTestProbe.frames["split-chat-list-column"] != nil
                && MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
                && MsgrTestProbe.frames["chat-row-priya-lal"] != nil
        }
        return host
    }

    // MARK: - AC2

    func testSwitchingChatsKeepsEachDraftAndPreviewsItWhileTheOtherIsOpen() async throws {
        let host = try await started()

        // A is open with the draft "hello".
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-dad"), "no Dad row to tap")
        await waitForSplit("Dad's screen appears") { host.shown("dad") != nil }
        let modelA = try XCTUnwrap(host.shown("dad"))
        await waitForSplit("Dad's stored draft read landed") { modelA.isDraftLoaded }
        modelA.draft = "hello"
        await waitForSplit("the shell mirrors A's draft") { host.state.draft(for: "dad") == "hello" }
        XCTAssertNil(modelA.storedDraft, "a draft was written per keystroke instead of at the screen's teardown")

        // B is chosen: A's screen goes away and its draft reaches the store.
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-mara-okafor"))
        await waitForSplit("Mara's screen appears") { host.shown("mara-okafor") != nil }
        let modelB = try XCTUnwrap(host.shown("mara-okafor"))
        await waitForSplit("A's screen went away and its draft was stored") {
            !modelA.isVisible && modelA.storedDraft == "hello"
        }
        XCTAssertEqual(host.state.selectedConversationID, "mara-okafor")

        // A's row showed "Draft: hello" while B was open — in the model AND as rendered.
        await waitForSplit("A's row previews its draft") { host.row("dad")?.preview == "Draft: hello" }
        XCTAssertEqual(MsgrTestProbe.values["chat-row-dad"], "Draft: hello", "the row did not render the draft")
        XCTAssertNotEqual(host.row("mara-okafor")?.preview, "Draft: hello", "A's text leaked onto B's row")

        // B gets its own draft; A comes back.
        await waitForSplit("Mara's stored draft read landed") { modelB.isDraftLoaded }
        modelB.draft = "bye"
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-dad"))
        await waitForSplit("a NEW Dad screen appears") { host.shown("dad", excluding: [modelA]) != nil }
        let modelA2 = try XCTUnwrap(host.shown("dad", excluding: [modelA]))
        XCTAssertFalse(modelA2 === modelA, "the old screen survived the switch")
        await waitForSplit("A's draft is restored") { modelA2.draft == "hello" }
        XCTAssertEqual(Array(modelA2.draft.utf8), Array("hello".utf8))

        // B's draft is its own: stored on the switch, previewed on its row, never A's.
        await waitForSplit("B's draft is stored and previewed") {
            modelB.storedDraft == "bye" && host.row("mara-okafor")?.preview == "Draft: bye"
        }
        XCTAssertEqual(MsgrTestProbe.values["chat-row-mara-okafor"], "Draft: bye")
        XCTAssertNil(host.state.draft(for: "mara-okafor"), "B's session mirror outlived its screen")
    }

    // MARK: - AC3

    func testThePendingRequestBannerSitsAboveTheRowsAndOpensTheRequest() async throws {
        let host = try await started()
        await waitForSplit("the banner is drawn") { MsgrTestProbe.frames["chats-message-request"] != nil }

        // Shown, with the artboard's copy.
        XCTAssertEqual(
            MsgrTestProbe.values["chats-message-request"], "1 message request, Accept, block or report first"
        )
        // Above the rows: measured, both inside the chat list column.
        let column = try XCTUnwrap(MsgrTestProbe.frames["split-chat-list-column"])
        let banner = try XCTUnwrap(MsgrTestProbe.frames["chats-message-request"])
        let rowFrames = ChatListFixture.splitOrder.compactMap { MsgrTestProbe.frames["chat-row-\($0)"] }
        XCTAssertEqual(rowFrames.count, ChatListFixture.splitOrder.count, "not every row was measured")
        let firstRow = try XCTUnwrap(rowFrames.min { $0.minY < $1.minY })
        XCTAssertLessThanOrEqual(banner.maxY, firstRow.minY + 0.5, "the banner is not above the rows")
        XCTAssertTrue(column.insetBy(dx: -0.5, dy: -0.5).contains(banner), "the banner is outside the column")
        XCTAssertGreaterThanOrEqual(banner.height, MsgrMetric.splitChatsRequestHeight - 0.5)

        // Opens the request: the Message requests list inside the chat list column.
        XCTAssertTrue(MsgrTestProbe.activate("chats-message-request"))
        XCTAssertEqual(host.state.chatsColumnPath, [.requests])
        await waitForSplit("the Message requests screen appears in the column") {
            MsgrTestProbe.frames["message-requests-screen"] != nil
        }
        let screen = try XCTUnwrap(MsgrTestProbe.frames["message-requests-screen"])
        XCTAssertTrue(column.insetBy(dx: -0.5, dy: -0.5).contains(screen), "the list opened outside the column")

        // Its row opens the request's conversation in the conversation column.
        await waitForSplit("the request's row is listed") { MsgrTestProbe.actions["chat-row-request-unknown"] != nil }
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-request-unknown"))
        await waitForSplit("the request's conversation appears") { host.shown("request-unknown") != nil }
        XCTAssertEqual(host.state.selectedConversationID, "request-unknown")
        XCTAssertEqual(host.state.chatsColumnPath, [.requests], "choosing the request closed the list")
    }

    /// The request banner belongs to the unfiltered list: a folder's list has none, and All brings it back.
    func testAFolderListHasNoRequestBannerAndAllBringsItBack() async throws {
        let host = try await started()
        await waitForSplit("the banner is drawn") { MsgrTestProbe.frames["chats-message-request"] != nil }
        let work = try XCTUnwrap(host.chatList.sidebarFolders.first { $0.title == "Work" })

        host.chatList.select(work.filter)
        await waitForSplit("the banner leaves the Work list") { MsgrTestProbe.frames["chats-message-request"] == nil }
        XCTAssertNil(MsgrTestProbe.values["chats-message-request"])

        host.chatList.select(.all)
        await waitForSplit("the banner is back on All") { MsgrTestProbe.frames["chats-message-request"] != nil }
        XCTAssertNotNil(MsgrTestProbe.actions["chats-message-request"])
    }

    // MARK: - AC1 (sidebar), in the hosted layout

    func testTheSidebarListsEveryFolderWithItsCountAndWorkRetitlesAndFiltersTheList() async throws {
        let host = try await started()
        let identifiers = [
            "sidebar-all-chats", "sidebar-folder-Work", "sidebar-folder-Family", "sidebar-folder-Friends",
            "sidebar-unread",
        ]
        await waitForSplit("the folder rows are measured") {
            identifiers.allSatisfy { MsgrTestProbe.frames[$0] != nil && MsgrTestProbe.values[$0] != nil }
        }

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
        XCTAssertGreaterThanOrEqual(first.minY, settings.maxY - 0.5, "the folders sit under Settings")
        XCTAssertLessThanOrEqual(last.maxY, newFolder.minY + 0.5, "New folder is not below the last folder")
        XCTAssertEqual(MsgrTestProbe.values["chat-list-title"], "All chats")

        // Selecting Work retitles the list and lists only Work.
        XCTAssertTrue(MsgrTestProbe.activate("sidebar-folder-Work"))
        let workChats = try XCTUnwrap(ChatListFixture.splitFolderChatIDs["Work"])
        await waitForSplit("the list is retitled and filtered") {
            MsgrTestProbe.values["chat-list-title"] == "Work"
                && MsgrTestProbe.values["chat-list-rows"] == workChats.joined(separator: ",")
        }
        XCTAssertEqual(MsgrTestProbe.values["sidebar-folder-Work-selected"], "true")
        XCTAssertEqual(MsgrTestProbe.values["sidebar-all-chats-selected"], "false")
        XCTAssertEqual(host.state.selection, .chats)
        await waitForSplit("the banner is gone from the folder's list") {
            MsgrTestProbe.frames["chats-message-request"] == nil
        }
    }

    // MARK: - AC7 (the parts that need no sheet), in the hosted layout

    /// MSGR-32.5-IOS replaced MSGR-32.12-IOS's push at this width: at 1180 pt Chat info is the 360 pt inspector inside
    /// the conversation column (the push stays pinned where the inspector does not fit, `ChatInfoInspectorHostTests`).
    func testChatInfoOpensTheContactInspectorInTheConversationColumn() async throws {
        let host = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-mara-okafor"))
        await waitForSplit("Mara's header is drawn") { MsgrTestProbe.actions["conversation-chat-info"] != nil }

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        XCTAssertEqual(host.state.chatInfoConversationID, "mara-okafor")
        await waitForSplit("the contact inspector is drawn beside the chat") {
            MsgrTestProbe.values["conversation-info-screen"] == "inspector-contact"
                && MsgrTestProbe.frames["conversation-inspector"] != nil
        }
        // The chat list column was not navigated: it still shows its rows, and it keeps its place beside the chat.
        let chatList = try XCTUnwrap(MsgrTestProbe.frames["split-chat-list-column"])
        let conversation = try XCTUnwrap(MsgrTestProbe.frames["split-conversation-column"])
        XCTAssertGreaterThanOrEqual(conversation.minX, chatList.maxX - 0.5)
        XCTAssertNotNil(MsgrTestProbe.frames["chat-row-mara-okafor"], "the info replaced the chat list")
        XCTAssertEqual(host.state.chatsColumnPath, [], "the info was pushed onto the chat list column's stack")
        // Turning the switch off closes the inspector again.
        host.state.chatInfoConversationID = nil
        await waitForSplit("the contact inspector is closed") {
            MsgrTestProbe.values["conversation-info-screen"] == "none"
                && MsgrTestProbe.frames["conversation-inspector"] == nil
        }
    }

    func testChatInfoOnAGroupOpensTheGroupInspectorInTheConversationColumn() async throws {
        let host = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-tenants-union"))
        // The header draws (and registers Chat info) before the snapshot lands, while it still reads as a 1:1 chat:
        // wait for the GROUP's header, or Chat info would open the contact profile instead of Group info.
        await waitForSplit("the group's header is drawn") {
            host.shown("tenants-union")?.isGroup == true
                && MsgrTestProbe.values["conversation-title"] == "Tenants Union"
                && MsgrTestProbe.actions["conversation-chat-info"] != nil
        }

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        XCTAssertEqual(host.state.chatInfoConversationID, "tenants-union")
        await waitForSplit("the group inspector is drawn in the conversation column") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.values["conversation-info-screen"] == "inspector-group"
        }
        let chatList = try XCTUnwrap(MsgrTestProbe.frames["split-chat-list-column"])
        let info = try XCTUnwrap(MsgrTestProbe.frames["conversation-inspector"])
        XCTAssertGreaterThanOrEqual(info.minX, chatList.maxX - 0.5, "the inspector opened inside the chat list column")
        XCTAssertNil(MsgrTestProbe.frames["group-info-screen"], "the inspector was a pushed screen")
    }

    func testTheNewMessageButtonAndTheNewFolderRowSetTheirSheets() async throws {
        let host = try await started()
        await waitForSplit("the sheet openers are drawn") {
            MsgrTestProbe.actions["chats-new-message"] != nil && MsgrTestProbe.actions["sidebar-new-folder"] != nil
        }
        XCTAssertNil(host.state.chatsSheet)

        XCTAssertTrue(MsgrTestProbe.activate("chats-new-message"))
        XCTAssertEqual(host.state.chatsSheet, .newMessage)
        host.state.chatsSheet = nil
        XCTAssertTrue(MsgrTestProbe.activate("sidebar-new-folder"))
        XCTAssertEqual(host.state.chatsSheet, .newFolder)
        XCTAssertEqual(host.chatList.folders.count, 3, "the New folder row changed the folders before the sheet saved")
    }

    func testNoChatIsOpenedUntilOneIsChosen() async throws {
        let host = try await started()

        XCTAssertNil(host.state.selectedConversationID)
        XCTAssertTrue(host.log.models.isEmpty, "a chat was opened by itself, which would mark it read")
        XCTAssertNil(MsgrTestProbe.frames["split-conversation-column"])
    }
}
