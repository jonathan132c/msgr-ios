@testable import MsgrCameraFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-31.14-IOS: the review-and-send screen's values equal design/msgr/CameraSend.dc.html's inline styles, through
/// MsgrDesign tokens only.
final class CameraSendStyleTests: XCTestCase {
    func testTheSheetAndCaptureGeometry() {
        XCTAssertEqual(CameraSendStyle.sheetHeight, 330)
        XCTAssertEqual(CameraSendStyle.sheetCornerRadius, 26)
        XCTAssertEqual(CameraSendStyle.captureCornerRadius, 24)
        XCTAssertEqual(CameraSendStyle.sheetTopPadding, 14)
        XCTAssertEqual(CameraSendStyle.sheetSidePadding, 16)
        XCTAssertEqual(CameraSendStyle.sheetBottomPadding, 30)
        XCTAssertEqual(CameraSendStyle.sheetFill, MsgrColor.background)
    }

    func testTheOptionsRowAndMessageField() {
        XCTAssertEqual(CameraSendStyle.optionsGap, 12, "bottom: 342px = 330 + 12")
        XCTAssertEqual(CameraSendStyle.fieldHeight, 44)
        XCTAssertEqual(CameraSendStyle.fieldCornerRadius, 22)
        XCTAssertEqual(CameraSendStyle.fieldPadding, 16)
        XCTAssertEqual(CameraSendStyle.fieldFill, MsgrColor.cameraSendMessageField)
        XCTAssertEqual(CameraSendStyle.fieldInk, MsgrColor.cameraSendMessageInk)
    }

    func testTheSearchFieldAndRows() {
        XCTAssertEqual(CameraSendStyle.searchTop, 10)
        XCTAssertEqual(CameraSendStyle.searchHeight, 40)
        XCTAssertEqual(CameraSendStyle.searchCornerRadius, 13)
        XCTAssertEqual(CameraSendStyle.searchFill, MsgrColor.surface)
        XCTAssertEqual(CameraSendStyle.rowHeight, 52)
        XCTAssertEqual(CameraSendStyle.rowGap, 12)
        XCTAssertEqual(CameraSendStyle.avatarSize, 38)
        XCTAssertEqual(CameraSendStyle.avatarCornerRadius, 13)
    }

    func testTheCheckboxFillsWithTheAccentFadeWhenChecked() {
        XCTAssertEqual(CameraSendStyle.checkboxSize, 22)
        XCTAssertEqual(CameraSendStyle.checkboxBorderWidth, 2)
        XCTAssertEqual(CameraSendStyle.checkboxFill, MsgrColor.accentFade)
        XCTAssertEqual(CameraSendStyle.checkInk, MsgrColor.onAccent)
        XCTAssertEqual(CameraSendStyle.checkboxRing, MsgrColor.cameraSendCheckboxRing)
    }

    func testSendIsTheAccentFadeOnlyWithSomebodyPicked() {
        XCTAssertEqual(CameraSendStyle.buttonHeight, 50)
        XCTAssertEqual(CameraSendStyle.buttonCornerRadius, 17)
        XCTAssertEqual(CameraSendStyle.sendFill(enabled: true), .fade(MsgrColor.accentFade))
        XCTAssertEqual(CameraSendStyle.sendFill(enabled: false), .flat(MsgrColor.raised))
        XCTAssertEqual(CameraSendStyle.sendInk(enabled: true), MsgrColor.onAccent)
        XCTAssertEqual(CameraSendStyle.sendInk(enabled: false), MsgrColor.muted)
    }

    func testAChatKeepsItsTint() {
        let tint = CameraSendStyle.tint(for: "c-mara")
        XCTAssertEqual(tint.background, CameraSendStyle.tint(for: "c-mara").background)
        XCTAssertEqual(CameraSendStyle.myStoryTint.background, MsgrColor.avatarTints[0].background)
    }
}
