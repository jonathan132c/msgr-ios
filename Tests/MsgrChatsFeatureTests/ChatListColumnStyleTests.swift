@testable import MsgrChatsFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.12-IOS: the iPad chat list column's roles resolve to design/msgr/iPadMain.dc.html's inline values, each
/// through a MsgrDesign token (`ChatListColumnStyle`), and the compact list's own style is left as it was.
final class ChatListColumnStyleTests: XCTestCase {
    func testTheHeaderMatchesTheArtboard() {
        XCTAssertEqual(ChatListColumnStyle.headerHeight, 56)
        XCTAssertEqual(ChatListColumnStyle.headerPadding, EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16))
        XCTAssertEqual(ChatListColumnStyle.headerGap, 8)
        XCTAssertEqual(ChatListColumnStyle.titleSize, 28)
        XCTAssertEqual(ChatListColumnStyle.titleTracking, -0.5)
        XCTAssertEqual(ChatListColumnStyle.width, 340)
        XCTAssertEqual(ChatListColumnStyle.borderWidth, 1)
        XCTAssertEqual(ChatListColumnStyle.border, MsgrColor.raised)
    }

    func testTheNewMessageButtonIsA44PointAccentFadeTile() {
        XCTAssertEqual(ChatListColumnStyle.newMessageSize, 44)
        XCTAssertEqual(MsgrMetric.splitChatsNewMessageRadius, 15)
        XCTAssertGreaterThanOrEqual(ChatListColumnStyle.newMessageSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(ChatListColumnStyle.newMessageIconSize, 22)
        XCTAssertEqual(ChatListColumnStyle.newMessageFill, MsgrColor.accentFade)
        XCTAssertEqual(ChatListColumnStyle.newMessageInk, MsgrColor.onAccent)
        XCTAssertEqual(ChatListColumnStyle.newMessageLabel, "New message", "the spoken label carries no shortcut")
        XCTAssertEqual(ChatListColumnStyle.newMessageTooltip, "New message (⌘N)", "the artboard's title attribute")
    }

    func testTheSearchFieldShowsTheArtboardsCommandFChip() {
        XCTAssertEqual(ChatListColumnStyle.searchHintText, "⌘F")
        XCTAssertEqual(ChatListColumnStyle.searchHintSize, 12)
        XCTAssertEqual(
            ChatListColumnStyle.searchHintPadding, EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
        )
        XCTAssertEqual(ChatListColumnStyle.searchHintBorderWidth, 1)
        XCTAssertEqual(ChatListColumnStyle.searchHintBorder, MsgrColor.border, "the chip's outline is --line")
        XCTAssertEqual(ChatListColumnStyle.searchHintInk, MsgrColor.muted)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHintRadius, 6)
    }

    func testTheSearchFieldMatchesTheArtboard() {
        XCTAssertEqual(ChatListColumnStyle.searchPrompt, "Search on this device")
        XCTAssertEqual(ChatListColumnStyle.searchPadding, EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
        XCTAssertEqual(ChatListColumnStyle.searchHeight, 44)
        XCTAssertEqual(ChatListColumnStyle.searchInnerPadding, 14)
        XCTAssertEqual(ChatListColumnStyle.searchGap, 10)
        XCTAssertEqual(ChatListColumnStyle.searchIconSize, 20)
        XCTAssertEqual(MsgrMetric.splitChatsSearchRadius, 14)
        XCTAssertEqual(ChatListColumnStyle.searchFill, MsgrColor.surface, "the artboard's field is --surface")
        XCTAssertNotEqual(ChatListColumnStyle.searchFill, ChatListStyle.searchBackground, "the compact one is surface2")
    }

    func testTheListPaneAndTheSelectedRowMatchTheArtboard() {
        XCTAssertEqual(ChatListColumnStyle.listPadding, EdgeInsets(top: 0, leading: 8, bottom: 20, trailing: 8))
        XCTAssertEqual(ChatListColumnStyle.rowGap, 2)
        XCTAssertEqual(ChatListColumnStyle.rowPadding, 12)
        XCTAssertEqual(ChatListColumnStyle.selectedRowFill, MsgrColor.surface)
        XCTAssertEqual(MsgrMetric.splitChatsRowRadius, 18, "the selected row's shape radius")
    }

    func testTheRequestBannerMatchesTheArtboard() {
        XCTAssertEqual(ChatListColumnStyle.requestHeight, 56)
        XCTAssertEqual(ChatListColumnStyle.requestBottom, 4)
        XCTAssertEqual(ChatListColumnStyle.requestPadding, 10)
        XCTAssertEqual(MsgrMetric.splitChatsRequestRadius, 16)
        XCTAssertEqual(ChatListColumnStyle.requestFill, MsgrColor.neutralFade)
        XCTAssertEqual(ChatListColumnStyle.requestTile, 40)
        XCTAssertEqual(MsgrMetric.splitChatsRequestIconRadius, 13)
        XCTAssertEqual(ChatListColumnStyle.requestTileFill, MsgrColor.border, "the tile is the artboard's --line")
        XCTAssertEqual(ChatListColumnStyle.requestIconSize, 20)
        XCTAssertEqual(ChatListColumnStyle.requestTextGap, 2)
        XCTAssertEqual(ChatListColumnStyle.requestChevronSize, 18)
    }

    /// The compact list keeps its own values: this ticket added a column style, it changed none of these.
    func testTheCompactStyleIsUnchanged() {
        XCTAssertEqual(ChatListStyle.titleSize, 32)
        XCTAssertEqual(ChatListStyle.screenPadding, 20)
        XCTAssertEqual(ChatListStyle.requestRowHeight, 56)
        XCTAssertEqual(ChatListStyle.rowHeight, 68)
        XCTAssertEqual(ChatListStyle.searchCornerRadius, 16)
    }
}
