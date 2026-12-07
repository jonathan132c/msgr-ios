@testable import MsgrCameraFeature
import MsgrCore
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
        XCTAssertEqual(CameraSendStyle.searchCornerRadius, 13)
        XCTAssertEqual(CameraSendStyle.searchFill, MsgrColor.surface)
        XCTAssertEqual(CameraSendStyle.rowHeight, 52)
        XCTAssertEqual(CameraSendStyle.rowGap, 12)
        XCTAssertEqual(CameraSendStyle.avatarSize, 38)
        XCTAssertEqual(CameraSendStyle.avatarCornerRadius, 13)
    }

    /// MSGR-11.223-IOS: the search field's frame (`.frame(minHeight: searchHeight)`) is a touch target, so it is at
    /// least 44 pt — the shared search field height, not the artboard's 40 px.
    func testTheSearchFieldMeetsTheMinimumHitTarget() {
        XCTAssertGreaterThanOrEqual(CameraSendStyle.searchHeight, MsgrMetric.minHitTarget)
        XCTAssertEqual(CameraSendStyle.searchHeight, MsgrMetric.searchFieldHeight)
    }

    /// MSGR-11.223-IOS: the recipients-error line's Retry is a ≥ 44 pt button.
    func testTheRecipientsRetryMeetsTheMinimumHitTarget() {
        XCTAssertGreaterThanOrEqual(CameraSendStyle.retryMinSize, MsgrMetric.minHitTarget)
    }

    func testTheCheckboxFillsWithTheAccentFadeWhenChecked() {
        XCTAssertEqual(CameraSendStyle.checkboxSize, 22)
        XCTAssertEqual(CameraSendStyle.checkboxBorderWidth, 2)
        XCTAssertEqual(CameraSendStyle.checkboxFill, MsgrColor.accentFade)
        XCTAssertEqual(CameraSendStyle.checkInk, MsgrColor.onAccent)
        XCTAssertEqual(CameraSendStyle.checkboxRing, MsgrColor.timerInactiveRing, "the artboard's line-strong")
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

    /// The Send to tile draws a chat in the chat list's tint: the same `AvatarMonogram.tintIndex` the chat row uses.
    func testAChatIsDrawnInItsChatListTint() {
        let tints = MsgrColor.avatarTints
        for id in ["c-mara", "c-tenants-union", "c-older", "4f1c2a90-8e1b-4c55-9a51-0d6c3e2b7f11"] {
            let chatList = tints[AvatarMonogram.tintIndex(for: id, count: tints.count)]
            XCTAssertEqual(CameraSendStyle.tint(for: id).background, chatList.background, "\(id) changes tint")
        }
    }
}
