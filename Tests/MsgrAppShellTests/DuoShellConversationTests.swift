import AppKit
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-32.11-IOS, task 3: a conversation OPENED on the unfolded iPhone Duo (669 x 951 pt, regular) gets a column its
/// composer fits in. The composer row is fixed-width controls around the Message field — 12 pt padding each side, Add
/// attachment, Camera and the send / record button at 44 pt, three 8 pt gaps — so a column under that plus a 44 pt
/// field crushes or pushes a control off screen. Before the fix the conversation sat in the 81 pt detail column and
/// laid itself out 320 pt wide from x = 588, past the window's edge. Every frame read here is one the shell's
/// `AdaptiveShellProbe` reported after layout; every wait is bounded on the probe's own report.
@MainActor
final class DuoShellConversationTests: XCTestCase {
    private static let unfolded = CGSize(width: 669, height: 951)
    private static let conversationID = "duo-conversation"
    private static let accuracy: CGFloat = 0.5
    /// The composer row's fixed widths plus a 44 pt Message field, from the tokens the composer is drawn with.
    private static let composerMinWidth = 2 * MsgrMetric.composerHorizontalPadding + 4 * MsgrMetric.minHitTarget
        + 3 * MsgrMetric.composerGap

    private var window: NSWindow?

    override func tearDown() async throws {
        DuoShellProbe.uninstall()
        window?.close()
        window = nil
    }

    func testUnfoldedDuoOpenConversationFitsItsColumnWithTheSidebarShown() async throws {
        let state = ShellState()
        state.chatPath = [.conversation(Self.conversationID)]
        try await assertOpenConversationFits(state: state)
    }

    func testUnfoldedDuoOpenConversationFitsItsColumnWithTheSidebarHidden() async throws {
        let state = ShellState()
        state.chatPath = [.conversation(Self.conversationID)]
        state.toggleSidebar()
        XCTAssertFalse(state.isSidebarVisible)
        try await assertOpenConversationFits(state: state)
    }

    // MARK: - Clauses

    private func assertOpenConversationFits(state: ShellState) async throws {
        let probe = DuoShellProbe()
        let destinations = ShellDestinations(makeConversation: Self.makeConversation)
        let window = hostDuoShell(size: Self.unfolded, sizeClass: .regular, state: state, destinations: destinations)
        self.window = window
        await probe.wait(self, "the open conversation laid out") {
            probe.layouts.last?.layout == .regular && (probe.frames[.conversation]?.width ?? 0) > 0
                && (probe.frames[.contentColumn]?.width ?? 0) > 0
        }

        let screen = CGRect(origin: .zero, size: Self.unfolded)
        let conversation = try XCTUnwrap(probe.frames[.conversation])
        XCTAssertTrue(Self.contains(screen, conversation), "the conversation \(conversation) leaves the window")
        XCTAssertGreaterThanOrEqual(
            conversation.width, Self.composerMinWidth,
            "the conversation's column is \(conversation.width) pt: its composer row needs \(Self.composerMinWidth)"
        )
        if let sidebar = probe.sidebar, state.isSidebarVisible {
            XCTAssertGreaterThanOrEqual(conversation.minX, sidebar.maxX - Self.accuracy, "under the sidebar")
        }
        // It fills the column that shows it: the detail column where there is one, else the content column.
        let layout = SidebarStyle.columns(width: Self.unfolded.width, sidebarVisible: state.isSidebarVisible)
        let column = try XCTUnwrap(probe.frames[layout.showsDetail ? .detailColumn : .contentColumn])
        XCTAssertTrue(Self.contains(column, conversation), "the conversation \(conversation) overflows \(column)")
        XCTAssertEqual(conversation.width, column.width, accuracy: Self.accuracy)
    }

    // MARK: - Helpers

    /// A conversation screen with no store behind it (the open fails quietly), so only its layout is under test.
    private static let makeConversation: ConversationFactory = { id in
        ConversationModel(
            conversationID: id,
            makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .databaseMissing },
            messaging: NoopConversationMessaging()
        )
    }

    private static func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -accuracy, dy: -accuracy).contains(inner)
    }
}
