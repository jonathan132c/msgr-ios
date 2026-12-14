@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.5-IOS: every inspector value reaches the view through `ConversationInspectorStyle`, and each maps to the
/// artboard's number or an existing token (design/msgr/iPadGroupInfo.dc.html's `aside`).
final class ConversationInspectorStyleTests: XCTestCase {
    func testThePanelIsA360PtSurface2ColumnWithAOnePtRaisedLeadingBorder() {
        XCTAssertEqual(ConversationInspectorStyle.width, 360)
        XCTAssertEqual(ConversationInspectorStyle.borderWidth, 1)
        XCTAssertEqual(ConversationInspectorStyle.fill, MsgrColor.surface2)
        XCTAssertEqual(ConversationInspectorStyle.border, MsgrColor.raised)
    }

    func testTheHeaderIsFiftySixPointsWithA44PtCloseButton() {
        XCTAssertEqual(ConversationInspectorStyle.headerHeight, 56)
        XCTAssertEqual(ConversationInspectorStyle.headerPadding.leading, 20)
        XCTAssertEqual(ConversationInspectorStyle.headerPadding.trailing, 12)
        XCTAssertEqual(ConversationInspectorStyle.closeSize, 44)
        XCTAssertGreaterThanOrEqual(ConversationInspectorStyle.closeSize, MsgrMetric.minHitTarget)
    }

    func testTheMuteTileIsTheAccentFadeWhileMutedAndTheNeutralFadeOtherwise() {
        XCTAssertEqual(ConversationInspectorStyle.muteFill(isMuted: true), .fade(MsgrColor.accentFade))
        XCTAssertEqual(ConversationInspectorStyle.muteFill(isMuted: false), .fade(MsgrColor.neutralFade))
        XCTAssertEqual(ConversationInspectorStyle.muteInk(isMuted: true), MsgrColor.onAccent)
        XCTAssertEqual(ConversationInspectorStyle.muteInk(isMuted: false), MsgrColor.text)
    }

    func testTheActionGridIsFourTilesOf64PtOnTheNeutralFade() {
        XCTAssertEqual(ConversationInspectorStyle.actionColumns, 4)
        XCTAssertEqual(ConversationInspectorStyle.actionHeight, 64)
        XCTAssertEqual(ConversationInspectorStyle.actionGap, 8)
        XCTAssertEqual(ConversationInspectorStyle.actionFill.fade, MsgrColor.neutralFade)
        XCTAssertEqual(ConversationInspectorStyle.actionFill.fill(isEnabled: false), .flat(MsgrColor.surface))
    }

    func testTheCardsAndRowsFollowTheArtboardAndKeepAFortyFourPointSeeAll() {
        XCTAssertEqual(ConversationInspectorStyle.rowHeight, 52)
        XCTAssertEqual(ConversationInspectorStyle.memberRowHeight, 56)
        XCTAssertEqual(ConversationInspectorStyle.dividerInset, 46)
        XCTAssertEqual(ConversationInspectorStyle.cardFill, MsgrColor.surface)
        XCTAssertGreaterThanOrEqual(ConversationInspectorStyle.seeAllMinHeight, 44)
        XCTAssertEqual(ConversationInspectorStyle.addBorder, MsgrColor.timerInactiveRing)
    }

    /// MSGR-11.258-IOS: warnSoft (MSGR-27.8-IOS's soft destructive button), not the artboard's `--warn-tint`.
    func testLeaveGroupIsA48PtWarnSoftButton() {
        XCTAssertEqual(ConversationInspectorStyle.leaveHeight, 48)
        XCTAssertEqual(ConversationInspectorStyle.leaveFill, MsgrColor.warnSoft)
        XCTAssertEqual(ConversationInspectorStyle.leaveInk, MsgrColor.warn)
    }

    func testTheColumnHeaderButtonIsOnTheAccentFadeWhileTheInspectorShows() {
        XCTAssertEqual(ConversationStyle.columnButtonActiveFill, MsgrColor.accentFade)
        XCTAssertEqual(ConversationStyle.columnButtonActiveInk, MsgrColor.onAccent)
    }

    func testChromeShowsTheInspectorOnlyWithTheSwitchOnAndTheInspectorPlacement() {
        let isOn = Binding.constant(true)
        XCTAssertTrue(ConversationChrome.column(chatInfo: isOn, infoPlacement: .inspector).showsInspector)
        XCTAssertFalse(ConversationChrome.column(chatInfo: isOn).showsInspector, "push is the default placement")
        XCTAssertFalse(ConversationChrome.column(chatInfo: nil, infoPlacement: .inspector).showsInspector)
        let isOff = Binding.constant(false)
        XCTAssertFalse(ConversationChrome.column(chatInfo: isOff, infoPlacement: .inspector).showsInspector)
        XCTAssertEqual(ConversationChrome.screen.infoPlacement, .push)
    }
}
