@testable import MsgrChatsFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.6-IOS: the iPad New message form sheet's roles resolve to design/msgr/iPadNewMessage.dc.html's inline
/// values, each through a MsgrDesign token (`NewMessageSheetStyle`), and the compact sheet's own style is left alone.
final class NewMessageSheetStyleTests: XCTestCase {
    func testTheSheetIsA540By660DialogOnBackgroundWithALineBorder() {
        XCTAssertEqual(NewMessageSheetStyle.width, 540)
        XCTAssertEqual(NewMessageSheetStyle.height, 660)
        XCTAssertEqual(NewMessageSheetStyle.cornerRadius, 24)
        XCTAssertEqual(NewMessageSheetStyle.background, MsgrColor.background)
        XCTAssertEqual(NewMessageSheetStyle.border, MsgrColor.border)
        XCTAssertEqual(NewMessageSheetStyle.borderWidth, 1)
    }

    func testTheHeaderIs60PointsWithA96PointCancelColumnAndARaisedRule() {
        XCTAssertEqual(NewMessageSheetStyle.headerHeight, 60)
        XCTAssertEqual(NewMessageSheetStyle.headerSideColumn, 96)
        XCTAssertEqual(NewMessageSheetStyle.headerPadding, 8)
        XCTAssertEqual(NewMessageSheetStyle.headerBorder, MsgrColor.raised)
        XCTAssertEqual(NewMessageSheetStyle.cancelPadding, 12)
        XCTAssertGreaterThanOrEqual(NewMessageSheetStyle.minHitTarget, 44)
    }

    func testTheSearchFieldIsA44PointSurfaceField() {
        XCTAssertEqual(
            NewMessageSheetStyle.searchPadding, EdgeInsets(top: 14, leading: 16, bottom: 8, trailing: 16)
        )
        XCTAssertEqual(NewMessageSheetStyle.searchHeight, 44)
        XCTAssertEqual(NewMessageSheetStyle.searchInnerPadding, 14)
        XCTAssertEqual(NewMessageSheetStyle.searchGap, 10)
        XCTAssertEqual(NewMessageSheetStyle.searchIconSize, 20)
        XCTAssertEqual(NewMessageSheetStyle.searchFill, MsgrColor.surface)
        XCTAssertEqual(NewMessageSheetStyle.searchPlaceholder, MsgrColor.muted)
        XCTAssertEqual(NewMessageSheetStyle.searchText, MsgrColor.text)
    }

    func testTheRowsAre56PointsWithA40PointTile() {
        XCTAssertEqual(NewMessageSheetStyle.paneInsets, EdgeInsets(top: 4, leading: 8, bottom: 16, trailing: 8))
        XCTAssertEqual(NewMessageSheetStyle.rowHeight, 56)
        XCTAssertEqual(NewMessageSheetStyle.rowPadding, 10)
        XCTAssertEqual(NewMessageSheetStyle.rowGap, 12)
        XCTAssertEqual(NewMessageSheetStyle.tileSize, 40)
        XCTAssertEqual(NewMessageSheetStyle.tileIconSize, 20)
        XCTAssertEqual(NewMessageSheetStyle.actionTileFill, MsgrColor.neutralFade)
        XCTAssertEqual(NewMessageSheetStyle.handleInk, MsgrColor.muted)
        XCTAssertGreaterThanOrEqual(NewMessageSheetStyle.rowHeight, NewMessageSheetStyle.minHitTarget)
    }

    func testAContactTileUsesTheAvatarTintsAndWrapsAnOutOfRangeIndex() {
        let tints = MsgrColor.avatarTints
        XCTAssertEqual(NewMessageSheetStyle.tint(forIndex: 0).background, tints[0].background)
        XCTAssertEqual(NewMessageSheetStyle.tint(forIndex: tints.count + 1).background, tints[1].background)
    }

    func testTheSectionLabelAndEmptyStateAreMutedThirteenPointText() {
        XCTAssertEqual(NewMessageSheetStyle.sectionInsets, EdgeInsets(top: 12, leading: 10, bottom: 6, trailing: 10))
        XCTAssertEqual(NewMessageSheetStyle.sectionInk, MsgrColor.muted)
        XCTAssertEqual(NewMessageSheetStyle.emptyInsets, EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        XCTAssertEqual(NewMessageSheetStyle.emptyInk, MsgrColor.muted)
        XCTAssertEqual(NewMessageSheetStyle.emptyLineSpacing, 5, "18 pt line height on a 13 pt face")
    }

    func testTheCompactSheetKeepsItsOwnStyle() {
        XCTAssertEqual(ChatListStyle.searchBackground, MsgrColor.surface2)
        XCTAssertNotEqual(NewMessageSheetStyle.searchFill, ChatListStyle.searchBackground)
    }
}
