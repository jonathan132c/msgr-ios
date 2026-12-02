import Foundation
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-27.12-IOS AC1 / AC3: the chat list header's secondary icon button, an unselected folder chip and a received
/// message bubble are DRAWN with the shared neutral fade (design/msgr/DesignSystem.dc.html `--neutral-fade`), in both
/// themes, measured in the rendered pixels: just inside the top-leading corner the theme's `neutral1`, just inside the
/// bottom-trailing corner `neutral2` (each mixed by exactly the share a 135° gradient reaches there). The former flat
/// `surface` / `surface2` fills and the unfilled chip fail those assertions. A DISABLED secondary control renders flat
/// (both corners its former token) — the header button and Add members' "Select people to add" — while the same
/// enabled control fades.
@MainActor
final class NeutralFadeRenderTests: XCTestCase {
    private static let tile = CGSize(width: 120, height: 120)

    // MARK: AC1 — the three components

    func testTheHeaderIconButtonFadesFromNeutral1ToNeutral2() throws {
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(headerButton(enabled: true), size: Self.tile, scheme: scheme)
            let fill = try NeutralRender.componentBounds(render)
            XCTAssertEqual(fill.width, ChatListStyle.headerButtonSize, accuracy: AccentRender.slack, "\(fill)")
            try NeutralRender.assertFade(
                render, in: fill, radius: ChatListStyle.headerButtonCornerRadius, "header icon button", scheme
            )
        }
    }

    func testAnUnselectedFolderChipFadesFromNeutral1ToNeutral2UnderItsBorder() throws {
        let chip = FolderChipLabel(title: "Work", isSelected: false)
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(chip, size: CGSize(width: 160, height: 80), scheme: scheme)
            let fill = try NeutralRender.componentBounds(render)
            XCTAssertEqual(fill.height, ChatListStyle.chipHeight, accuracy: AccentRender.slack, "\(fill)")
            try NeutralRender.assertFade(render, in: fill, radius: fill.height / 2, "unselected chip", scheme)
            // The outline stays: the capsule's leftmost column, mid-height, is the `border` hairline.
            let edge = try XCTUnwrap(render.rgb(at: CGPoint(x: fill.minX + 0.5, y: fill.midY)))
            let border = try AccentRender.swatch(ChatListStyle.chipBorder, scheme)
            XCTAssertLessThan(edge.distance(to: border), AccentRender.tolerance, "chip border in \(scheme): \(edge)")
        }
    }

    func testAReceivedBubbleFadesFromNeutral1ToNeutral2() throws {
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(
                Self.bubble(Self.receivedRow), size: CGSize(width: 390, height: 120), scheme: scheme
            )
            let fill = try NeutralRender.componentBounds(render)
            try NeutralRender.assertFade(
                render, in: fill, radius: ConversationStyle.bubbleCornerRadius, "received bubble", scheme
            )
        }
    }

    // MARK: AC3 — disabled stays flat

    func testADisabledHeaderIconButtonRendersFlat() throws {
        for scheme in NeutralRender.schemes {
            let render = try NeutralRender.draw(headerButton(enabled: false), size: Self.tile, scheme: scheme)
            let fill = try NeutralRender.componentBounds(render)
            try NeutralRender.assertFlat(
                render, in: fill, radius: ChatListStyle.headerButtonCornerRadius, is: MsgrColor.surface,
                "disabled header icon button", scheme
            )
        }
    }

    /// Add members' footer button with nothing picked: disabled exactly as the screen draws it (`kind: .disabled` and
    /// `.disabled(true)`) it is flat `surface2`; the same component as an enabled secondary button fades.
    func testTheDisabledSelectPeopleButtonRendersFlatWhileTheEnabledSecondaryButtonFades() throws {
        let size = CGSize(width: 320, height: 90)
        for scheme in NeutralRender.schemes {
            let disabled = try NeutralRender.draw(
                Self.addMembersButton(kind: .disabled).disabled(true), size: size, scheme: scheme
            )
            try NeutralRender.assertFlat(
                disabled, in: NeutralRender.componentBounds(disabled), radius: AddMembersStyle.buttonCornerRadius,
                is: MsgrColor.surface2, "disabled Select people to add", scheme
            )
            let enabled = try NeutralRender.draw(Self.addMembersButton(kind: .secondary), size: size, scheme: scheme)
            try NeutralRender.assertFade(
                enabled, in: NeutralRender.componentBounds(enabled), radius: AddMembersStyle.buttonCornerRadius,
                "enabled secondary button", scheme
            )
        }
    }

    // MARK: Fixtures

    /// The chat list header's Camera button exactly as `ChatListView` builds it.
    private func headerButton(enabled: Bool) -> some View {
        Button {} label: {
            HeaderIcon(systemName: "camera")
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!enabled)
    }

    private static func addMembersButton(kind: AddMembersButton.Kind) -> some View {
        AddMembersButton(title: "Select people to add", kind: kind, identifier: "add-members-add") {}
            .frame(width: 280)
    }

    private static let receivedRow = ConversationRow(
        id: "received", kind: .incoming, text: "Did the draft agreement come through?", caption: "13:58",
        quoteAuthor: nil, quoteText: nil, action: nil, isSafetyNumberChange: false
    )

    /// One row of the message list exactly as the screen draws it, over a model that is never started.
    static func bubble(_ row: ConversationRow) -> some View {
        let model = ConversationModel(
            conversationID: "fixture",
            makeStore: { () throws(MsgrStorageError) -> MessageStore in throw .databaseMissing },
            messaging: NoopConversationMessaging()
        )
        return MessageBubbleView(row: row, model: model, onQuote: {})
    }
}
