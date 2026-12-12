@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrDesign
import UIKit
import XCTest

/// MSGR-32.5-IOS AC3, the proof of record: the info inspector is open at the literal regular width, the window's size
/// class flips to compact (`window.traitOverrides`, the real UIKit trait change an iPad entering Split View produces),
/// and the conversation is still shown with its info not lost from navigation — the compact layout pushes the existing
/// Group info / contact profile — and Back returns to the conversation. `SplitShellHarness` hosts the production
/// `AdaptiveShellView` in a 1180 x 820 `UIWindow` over a seeded encrypted store; every clause reads what the views
/// rendered (`MsgrTestProbe`) and the shared `ShellState`, and every wait is on the effect's own signal, bounded.
@MainActor
final class ChatInfoInspectorFlipTests: XCTestCase {
    private var harness: SplitShellHarness?

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    private func started() async throws -> SplitShellHarness {
        let harness = try SplitShellHarness()
        self.harness = harness
        await waitForProbe("the chat list is laid out") {
            MsgrTestProbe.frames["split-chat-list-column"] != nil
                && MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
        }
        return harness
    }

    /// Clause 3a: opens `row`'s chat and its Chat info at regular width and waits for the inspector's measured frame.
    private func openInspector(row: String, title: String, kind: String, in harness: SplitShellHarness) async throws {
        XCTAssertTrue(MsgrTestProbe.activate(row))
        await waitForProbe("\(title)'s header is drawn") {
            MsgrTestProbe.actions["conversation-chat-info"] != nil
                && MsgrTestProbe.values["conversation-title"] == title
        }
        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))
        await waitForProbe("the \(kind) inspector is drawn at 360 pt") {
            MsgrTestProbe.values["conversation-info-screen"] == "inspector-\(kind)"
                && MsgrTestProbe.frames["conversation-inspector"]?.width == 360
        }
        XCTAssertEqual(harness.state.selectedConversationID, row.replacingOccurrences(of: "chat-row-", with: ""))
    }

    private func flipToCompact(_ harness: SplitShellHarness) {
        harness.window.traitOverrides.horizontalSizeClass = .compact
    }

    /// Clauses 3a-3d for a group (Group info) and for a contact (the contact profile).
    private func assertTheInfoSurvivesTheFlip(
        row: String, title: String, kind: String, pushed: String, back: String
    ) async throws {
        let harness = try await started()
        try await openInspector(row: row, title: title, kind: kind, in: harness)
        let conversationID = try XCTUnwrap(harness.state.selectedConversationID)

        // Clause 3b: the size class flips; the conversation is shown, the inspector is not.
        flipToCompact(harness)
        // Clause 3c: the info is not lost — it is the pushed screen of the compact stack, still named by the shell.
        await waitForProbe("the compact conversation shows the info as a pushed screen") {
            MsgrTestProbe.values["conversation-info-screen"] == pushed && MsgrTestProbe.actions[back] != nil
        }
        XCTAssertNil(MsgrTestProbe.frames["conversation-inspector"], "the inspector survived into the compact layout")
        XCTAssertEqual(harness.state.selection, .chats)
        XCTAssertEqual(harness.state.chatPath.last, .conversation(conversationID))
        XCTAssertEqual(harness.state.chatInfoConversationID, conversationID, "the info was lost on the flip")

        // Clause 3d: Back pops the info and returns to the conversation; the switch is off, the chat stays open.
        XCTAssertTrue(MsgrTestProbe.activate(back))
        await waitForProbe("the info is popped") { MsgrTestProbe.values["conversation-info-screen"] == "none" }
        XCTAssertNil(harness.state.chatInfoConversationID)
        XCTAssertEqual(harness.state.chatPath.last, .conversation(conversationID))
        XCTAssertEqual(harness.state.selection, .chats)
    }

    func testAGroupsInspectorBecomesItsPushedGroupInfoOnTheFlipAndBackReturnsToTheConversation() async throws {
        try await assertTheInfoSurvivesTheFlip(
            row: "chat-row-tenants-union", title: "Tenants Union", kind: "group", pushed: "group", back: "group-back"
        )
    }

    func testAContactsInspectorBecomesItsPushedProfileOnTheFlipAndBackReturnsToTheConversation() async throws {
        try await assertTheInfoSurvivesTheFlip(
            row: "chat-row-mara-okafor", title: "Mara Okafor", kind: "contact", pushed: "contact",
            back: "contact-profile-back"
        )
    }
}
