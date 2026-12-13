import MsgrDesign
import XCTest

/// MSGR-32.6-IOS: the iPad New message form sheet's tokens (`Tokens+NewMessage`) are
/// design/msgr/iPadNewMessage.dc.html's inline values, one assertion per artboard value, so a drifting token fails here
/// and not on a device. (No colour is added: the sheet reuses existing tokens, which `TokensSweepTests` keeps hex-free
/// outside Tokens*.swift.)
final class TokensNewMessageTests: XCTestCase {
    func testTheSheetIs540By660WithARadius24OnePointBorder() {
        XCTAssertEqual(MsgrMetric.newMessageSheetWidth, 540)
        XCTAssertEqual(MsgrMetric.newMessageSheetHeight, 660)
        XCTAssertEqual(MsgrMetric.newMessageSheetRadius, 24)
        XCTAssertEqual(MsgrMetric.newMessageSheetBorderWidth, 1)
    }

    func testTheHeader() {
        XCTAssertEqual(MsgrMetric.newMessageHeaderHeight, 60)
        XCTAssertEqual(MsgrMetric.newMessageHeaderSideColumn, 96)
        XCTAssertEqual(MsgrMetric.newMessageHeaderPadding, 8)
        XCTAssertEqual(MsgrMetric.newMessageHeaderBorderWidth, 1)
        XCTAssertEqual(MsgrMetric.newMessageCancelPadding, 12)
        XCTAssertEqual(MsgrMetric.newMessageCancelRadius, 14)
        XCTAssertEqual(MsgrMetric.newMessageTitleSize, 17)
    }

    func testTheSearchField() {
        XCTAssertEqual(MsgrMetric.newMessageSearchTop, 14)
        XCTAssertEqual(MsgrMetric.newMessageSearchHorizontal, 16)
        XCTAssertEqual(MsgrMetric.newMessageSearchBottom, 8)
        XCTAssertEqual(MsgrMetric.newMessageSearchHeight, 44)
        XCTAssertEqual(MsgrMetric.newMessageSearchRadius, 14)
        XCTAssertEqual(MsgrMetric.newMessageSearchPadding, 14)
        XCTAssertEqual(MsgrMetric.newMessageSearchGap, 10)
        XCTAssertEqual(MsgrMetric.newMessageSearchIconSize, 20)
    }

    func testThePaneAndRows() {
        XCTAssertEqual(MsgrMetric.newMessagePaneTop, 4)
        XCTAssertEqual(MsgrMetric.newMessagePaneHorizontal, 8)
        XCTAssertEqual(MsgrMetric.newMessagePaneBottom, 16)
        XCTAssertEqual(MsgrMetric.newMessageRowHeight, 56)
        XCTAssertEqual(MsgrMetric.newMessageRowPadding, 10)
        XCTAssertEqual(MsgrMetric.newMessageRowRadius, 16)
        XCTAssertEqual(MsgrMetric.newMessageRowGap, 12)
        XCTAssertEqual(MsgrMetric.newMessageTileSize, 40)
        XCTAssertEqual(MsgrMetric.newMessageTileRadius, 13)
        XCTAssertEqual(MsgrMetric.newMessageTileIconSize, 20)
        XCTAssertEqual(MsgrMetric.newMessageTileInitialsSize, 14)
    }

    func testTheSectionLabelAndEmptyState() {
        XCTAssertEqual(MsgrMetric.newMessageSectionSize, 13)
        XCTAssertEqual(MsgrMetric.newMessageSectionTop, 12)
        XCTAssertEqual(MsgrMetric.newMessageSectionHorizontal, 10)
        XCTAssertEqual(MsgrMetric.newMessageSectionBottom, 6)
        XCTAssertEqual(MsgrMetric.newMessageEmptySize, 13)
        XCTAssertEqual(MsgrMetric.newMessageEmptyLineHeight, 18)
        XCTAssertEqual(MsgrMetric.newMessageEmptyVertical, 8)
        XCTAssertEqual(MsgrMetric.newMessageEmptyHorizontal, 10)
    }

    func testRowsAndTheSearchFieldKeepA44PointTarget() {
        XCTAssertGreaterThanOrEqual(MsgrMetric.newMessageRowHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(MsgrMetric.newMessageSearchHeight, MsgrMetric.minHitTarget)
    }
}
