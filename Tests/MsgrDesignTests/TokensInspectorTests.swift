import MsgrDesign
import XCTest

/// MSGR-32.5-IOS: the info inspector's tokens (`Tokens+Inspector`) are design/msgr/iPadGroupInfo.dc.html's inline
/// values, one assertion per artboard value, so a drifting token fails here and not on a device. (No colour is added:
/// the inspector reuses existing tokens, which `TokensSweepTests` keeps hex-free outside Tokens*.swift.)
final class TokensInspectorTests: XCTestCase {
    func testThePanelAndTheNarrowedChatList() {
        XCTAssertEqual(MsgrMetric.inspectorWidth, 360)
        XCTAssertEqual(MsgrMetric.inspectorChatListWidth, 320)
        XCTAssertEqual(MsgrMetric.inspectorBorderWidth, 1)
    }

    func testTheHeader() {
        XCTAssertEqual(MsgrMetric.inspectorHeaderHeight, 56)
        XCTAssertEqual(MsgrMetric.inspectorHeaderLeading, 20)
        XCTAssertEqual(MsgrMetric.inspectorHeaderTrailing, 12)
        XCTAssertEqual(MsgrMetric.inspectorTitleSize, 17)
        XCTAssertEqual(MsgrMetric.inspectorCloseSize, 44)
        XCTAssertEqual(MsgrMetric.inspectorCloseRadius, 14)
        XCTAssertEqual(MsgrMetric.inspectorCloseIconSize, 20)
    }

    func testThePaneAndTheHero() {
        XCTAssertEqual(MsgrMetric.inspectorPaneTop, 4)
        XCTAssertEqual(MsgrMetric.inspectorPaneHorizontal, 16)
        XCTAssertEqual(MsgrMetric.inspectorPaneBottom, 20)
        XCTAssertEqual(MsgrMetric.inspectorPaneGap, 16)
        XCTAssertEqual(MsgrMetric.inspectorHeroGap, 6)
        XCTAssertEqual(MsgrMetric.inspectorHeroAvatarSize, 80)
        XCTAssertEqual(MsgrMetric.inspectorHeroAvatarRadius, 26)
        XCTAssertEqual(MsgrMetric.inspectorHeroInitialsSize, 26)
        XCTAssertEqual(MsgrMetric.inspectorHeroNameTop, 4)
        XCTAssertEqual(MsgrMetric.inspectorHeroNameSize, 24)
        XCTAssertEqual(MsgrMetric.inspectorCaptionSize, 13)
    }

    func testTheActionGrid() {
        XCTAssertEqual(MsgrMetric.inspectorActionColumns, 4)
        XCTAssertEqual(MsgrMetric.inspectorActionGap, 8)
        XCTAssertEqual(MsgrMetric.inspectorActionHeight, 64)
        XCTAssertEqual(MsgrMetric.inspectorActionRadius, 16)
        XCTAssertEqual(MsgrMetric.inspectorActionInnerGap, 4)
        XCTAssertEqual(MsgrMetric.inspectorActionIconSize, 20)
    }

    func testTheCardsTheMembersAndLeaveGroup() {
        XCTAssertEqual(MsgrMetric.inspectorCardRadius, 18)
        XCTAssertEqual(MsgrMetric.inspectorRowHeight, 52)
        XCTAssertEqual(MsgrMetric.inspectorRowPadding, 14)
        XCTAssertEqual(MsgrMetric.inspectorRowGap, 12)
        XCTAssertEqual(MsgrMetric.inspectorRowIconSize, 20)
        XCTAssertEqual(MsgrMetric.inspectorDividerInset, 46)
        XCTAssertEqual(MsgrMetric.inspectorMembersHeaderPadding, 4)
        XCTAssertEqual(MsgrMetric.inspectorMemberRowHeight, 56)
        XCTAssertEqual(MsgrMetric.inspectorMemberAvatarSize, 36)
        XCTAssertEqual(MsgrMetric.inspectorMemberAvatarRadius, 12)
        XCTAssertEqual(MsgrMetric.inspectorMemberInitialsSize, 13)
        XCTAssertEqual(MsgrMetric.inspectorAddIconSize, 18)
        XCTAssertEqual(MsgrMetric.inspectorMembersPreviewCount, 3)
        XCTAssertEqual(MsgrMetric.inspectorLeaveHeight, 48)
        XCTAssertEqual(MsgrMetric.inspectorLeaveRadius, 16)
    }

    func testEveryControlKeepsAFortyFourPointHitTarget() {
        XCTAssertGreaterThanOrEqual(MsgrMetric.inspectorCloseSize, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(MsgrMetric.inspectorActionHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(MsgrMetric.inspectorRowHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(MsgrMetric.inspectorMemberRowHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(MsgrMetric.inspectorLeaveHeight, MsgrMetric.minHitTarget)
    }
}
