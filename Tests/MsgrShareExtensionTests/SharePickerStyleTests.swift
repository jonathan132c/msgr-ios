import MsgrDesign
@testable import MsgrShareExtension
import SwiftUI
import XCTest

/// MSGR-28.4-IOS: the picker's visual values are MsgrDesign tokens, and everything tappable is at least 44 pt.
final class SharePickerStyleTests: XCTestCase {
    func testEveryTappableTargetIsAtLeast44Points() {
        XCTAssertEqual(MsgrMetric.minHitTarget, 44)
        XCTAssertEqual(SharePickerStyle.rowMinHeight, MsgrMetric.minHitTarget)
        // The row's drawn minimum height: the row token, never below the hit target.
        XCTAssertGreaterThanOrEqual(max(SharePickerStyle.rowHeight, SharePickerStyle.rowMinHeight), 44)
        XCTAssertEqual(SharePickerStyle.rowHeight, MsgrMetric.settingsRowHeight)
        XCTAssertEqual(SharePickerStyle.cancelMinSize, 44)
        XCTAssertGreaterThanOrEqual(SharePickerStyle.headerHeight, 44)
    }

    func testColorsAndFacesAreDesignTokens() {
        XCTAssertEqual(SharePickerStyle.background, MsgrColor.background)
        XCTAssertEqual(SharePickerStyle.rowBackground, MsgrColor.surface)
        XCTAssertEqual(SharePickerStyle.rowNameColor, MsgrColor.text)
        XCTAssertEqual(SharePickerStyle.titleColor, MsgrColor.text)
        XCTAssertEqual(SharePickerStyle.cancelColor, MsgrColor.accent)
        XCTAssertEqual(SharePickerStyle.noticeColor, MsgrColor.muted)
        XCTAssertEqual(SharePickerStyle.rowFace, MsgrFont.bodyMedium)
        XCTAssertEqual(SharePickerStyle.titleFace, MsgrFont.bodySemiBold)
        XCTAssertEqual(SharePickerStyle.screenPadding, MsgrMetric.screenPadding)
        XCTAssertEqual(SharePickerStyle.rowNameSize, MsgrMetric.rowNameSize)
    }
}
