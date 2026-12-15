@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.5-IOS on the production views: `SplitShellView` hosted at the artboard's 1180 x 820 over a seeded encrypted
/// store, real models, driven through the exact closures its buttons hold (`MsgrTestProbe.activate`) and read back
/// from MEASURED frames — the 360 pt inspector, the chat list narrowing from 340 to 320 pt, the sidebar going and
/// returning, the conversation keeping its room — never from element presence alone. The width-fallback (the push kept
/// where the inspector does not fit) and the size-class flip with the inspector open are pinned here too. Every wait
/// is on the effect's own signal, bounded.
@MainActor
final class ChatInfoInspectorHostTests: XCTestCase {
    private var host: SplitChatsHost?

    override func tearDown() async throws {
        host?.tearDown()
        host = nil
    }

    private func started(
        size: CGSize = CGSize(width: 1180, height: 820), adaptive: Bool = false
    ) async throws -> SplitChatsHost {
        let host = try SplitChatsHost(size: size, adaptive: adaptive)
        self.host = host
        await waitForSplit("the split view lays out its columns and the seven rows") {
            MsgrTestProbe.frames["split-chat-list-column"] != nil
                && MsgrTestProbe.values["chat-list-rows"] == ChatListFixture.splitOrder.joined(separator: ",")
                && MsgrTestProbe.frames["chat-row-priya-lal"] != nil
        }
        return host
    }

    /// Opens the Tenants Union group in the conversation column and waits for its GROUP header, which registers Chat
    /// info (before the snapshot lands the header still reads as a 1:1 chat).
    private func openGroup(_ host: SplitChatsHost) async {
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-tenants-union"))
        await waitForSplit("the group's header is drawn") {
            host.shown("tenants-union")?.isGroup == true
                && MsgrTestProbe.values["conversation-title"] == "Tenants Union"
                && MsgrTestProbe.actions["conversation-chat-info"] != nil
                && MsgrTestProbe.frames["conversation-composer-bar"] != nil
        }
    }

    private func frame(_ id: String, file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        try XCTUnwrap(MsgrTestProbe.frames[id], "no measured frame for \(id)", file: file, line: line)
    }

    // MARK: - AC1

    /// Clauses 1a and 1b: Chat info shows a 360 pt inspector at the window's trailing edge, the list narrows 340 ->
    /// 320, the sidebar goes, and the conversation stays beside it with the composer's room.
    func testChatInfoOpensA360PtInspectorBesideTheVisibleConversation() async throws {
        let host = try await started()
        await openGroup(host)
        XCTAssertEqual(try frame("split-chat-list-column").width, 340, accuracy: 0.5)
        XCTAssertNotNil(MsgrTestProbe.frames["sidebar"], "the sidebar is drawn before Chat info")

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))
        await waitForSplit("the inspector is laid out and the sidebar has gone") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.frames["sidebar"] == nil
                && MsgrTestProbe.values["conversation-info-screen"] == "inspector-group"
        }

        let inspector = try frame("conversation-inspector")
        XCTAssertEqual(inspector.width, 360, accuracy: 0.5)
        XCTAssertEqual(inspector.maxX, 1180, accuracy: 1, "the inspector is not at the window's trailing edge")
        let list = try frame("split-chat-list-column")
        XCTAssertEqual(list.width, 320, accuracy: 0.5, "the chat list did not narrow to the artboard's 320 pt")
        XCTAssertEqual(list.minX, 0, accuracy: 0.5, "the sidebar left a gap")
        let composer = try frame("conversation-composer-bar")
        XCTAssertLessThanOrEqual(composer.maxX, inspector.minX + 0.5, "the composer runs under the inspector")
        XCTAssertGreaterThanOrEqual(composer.minX, list.maxX - 1)
        XCTAssertGreaterThanOrEqual(composer.width, MsgrMetric.splitDetailMinWidth)
        XCTAssertEqual(MsgrTestProbe.values["conversation-title"], "Tenants Union")
        XCTAssertNil(MsgrTestProbe.frames["group-info-screen"], "the info was pushed instead of drawn beside the chat")
        // The artboard's header while the inspector shows: Video call and Hide chat info only.
        XCTAssertNil(MsgrTestProbe.actions["conversation-voice-call"], "Voice call is drawn beside the open inspector")
        XCTAssertNotNil(MsgrTestProbe.actions["conversation-video-call"])
        XCTAssertNotNil(MsgrTestProbe.actions["conversation-chat-info"])
    }

    /// Clause 1c: Chat info again hides the inspector and everything reflows back (list 340, sidebar returns, the
    /// composer grows into the room).
    func testChatInfoAgainHidesTheInspectorAndTheLayoutComesBack() async throws {
        let host = try await started()
        await openGroup(host)
        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))
        await waitForSplit("the inspector is laid out") { MsgrTestProbe.frames["conversation-inspector"] != nil }
        let openInspector = try frame("conversation-inspector")
        let openComposer = try frame("conversation-composer-bar")

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        await waitForSplit("the inspector is gone and the sidebar is back") {
            MsgrTestProbe.frames["conversation-inspector"] == nil && MsgrTestProbe.frames["sidebar"] != nil
        }
        XCTAssertNil(host.state.chatInfoConversationID)
        XCTAssertEqual(try frame("split-chat-list-column").width, 340, accuracy: 0.5)
        await waitForSplit("the composer grew into the room the inspector left") {
            (MsgrTestProbe.frames["conversation-composer-bar"]?.maxX ?? 0) > openInspector.minX
        }
        XCTAssertGreaterThan(try frame("conversation-composer-bar").width, openComposer.width)
        XCTAssertEqual(MsgrTestProbe.values["conversation-info-screen"], "none")
        // MSGR-17.12-IOS: with the inspector off the conversation is the unwrapped content, so the header is REBUILT
        // (not re-rendered) when the inspector closes, and its Voice call button's action registration races the old
        // header's teardown (two instances register and forget the same id). Read what the rebuilt header rendered
        // instead: it draws Voice call exactly while it reads "false" (`conversation-header-inspector-shown`).
        await waitForSplit("the rebuilt header draws Voice call") {
            MsgrTestProbe.values["conversation-header-inspector-shown"] == "false"
        }
    }

    /// Clause 1d: the inspector's own Close ("Close group info") hides it the same way.
    func testTheInspectorsCloseHidesItAndTheLayoutComesBack() async throws {
        let host = try await started()
        await openGroup(host)
        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))
        await waitForSplit("the inspector and its Close are drawn") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.actions["conversation-inspector-close"] != nil
        }

        XCTAssertTrue(MsgrTestProbe.activate("conversation-inspector-close"))

        await waitForSplit("the inspector is gone and the sidebar is back") {
            MsgrTestProbe.frames["conversation-inspector"] == nil && MsgrTestProbe.frames["sidebar"] != nil
        }
        XCTAssertNil(host.state.chatInfoConversationID)
        XCTAssertEqual(try frame("split-chat-list-column").width, 340, accuracy: 0.5)
    }

    func testTheContactInspectorIsThe360PtPanelToo() async throws {
        let host = try await started()
        XCTAssertTrue(MsgrTestProbe.activate("chat-row-mara-okafor"))
        await waitForSplit("Mara's header is drawn") {
            host.shown("mara-okafor") != nil && MsgrTestProbe.actions["conversation-chat-info"] != nil
        }

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        await waitForSplit("the contact inspector is laid out") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
                && MsgrTestProbe.values["conversation-info-screen"] == "inspector-contact"
        }
        XCTAssertEqual(try frame("conversation-inspector").width, 360, accuracy: 0.5)
        XCTAssertNil(MsgrTestProbe.actions["contact-profile-back"], "the inspector drew the profile's own Back row")
    }

    // MARK: - The width fallback

    /// The inspector needs 904 pt; the iPad Pro 11-inch in portrait (834 pt) keeps MSGR-32.12-IOS's push — nothing
    /// narrows, the sidebar stays and the group's info is the pushed screen.
    func testWhereTheInspectorDoesNotFitChatInfoStillPushesTheScreen() async throws {
        let host = try await started(size: CGSize(width: 834, height: 820))
        await openGroup(host)

        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))

        await waitForSplit("Group info is pushed in the conversation column") {
            MsgrTestProbe.frames["group-info-screen"] != nil
                && MsgrTestProbe.values["conversation-info-screen"] == "group"
        }
        XCTAssertNil(MsgrTestProbe.frames["conversation-inspector"], "an inspector was drawn in 834 pt")
        XCTAssertNotNil(MsgrTestProbe.frames["sidebar"], "the sidebar went for a push")
        XCTAssertEqual(try frame("split-chat-list-column").width, 340, accuracy: 0.5)
        XCTAssertEqual(host.state.chatInfoConversationID, "tenants-union")
    }

    // MARK: - AC3 (supporting: the size class flips with the inspector open)

    /// Clauses 3a-3d on the production shell: the inspector is open at regular width, the size class flips to compact,
    /// the conversation is shown with its group info pushed (not lost), and Back returns to the conversation.
    func testFlippingToCompactWithTheInspectorOpenPushesTheInfoAndBackReturnsToTheConversation() async throws {
        let host = try await started(adaptive: true)
        await openGroup(host)
        let regularModel = try XCTUnwrap(host.shown("tenants-union"))
        XCTAssertTrue(MsgrTestProbe.activate("conversation-chat-info"))
        await waitForSplit("the inspector is laid out at regular width") {
            MsgrTestProbe.frames["conversation-inspector"] != nil
        }

        host.flip(to: .compact)

        await waitForSplit("the compact conversation pushes the group's info") {
            MsgrTestProbe.values["conversation-info-screen"] == "group"
                && MsgrTestProbe.actions["group-back"] != nil
        }
        XCTAssertNil(MsgrTestProbe.frames["conversation-inspector"], "the inspector survived into the compact layout")
        XCTAssertEqual(host.state.chatPath.last, .conversation("tenants-union"))
        XCTAssertEqual(host.state.selection, .chats)
        XCTAssertEqual(host.state.chatInfoConversationID, "tenants-union", "the info was lost on the flip")
        XCTAssertNotNil(host.shown("tenants-union", excluding: [regularModel]), "no compact conversation screen")

        // Back pops the info; the conversation stays and the switch is off.
        XCTAssertTrue(MsgrTestProbe.activate("group-back"))
        await waitForSplit("the info is popped") { MsgrTestProbe.values["conversation-info-screen"] == "none" }
        XCTAssertNil(host.state.chatInfoConversationID)
        XCTAssertEqual(host.state.chatPath.last, .conversation("tenants-union"))
    }
}
