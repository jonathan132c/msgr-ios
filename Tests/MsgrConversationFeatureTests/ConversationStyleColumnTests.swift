@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-32.12-IOS: the conversation column's values (`ConversationStyle+Column`) against design/msgr/iPadMain.dc.html —
/// the 460 pt bubble cap in the column and the unchanged 280 pt on the compact screen, the 64 pt header and the list
/// paddings — and the chrome's defaults, so a screen nobody dresses stays the compact one.
final class ConversationStyleColumnTests: XCTestCase {
    func testTheBubbleCapIs460InTheColumnAnd280OnTheScreen() {
        XCTAssertEqual(ConversationStyle.bubbleMaxWidth(for: .column), 460)
        XCTAssertEqual(ConversationStyle.bubbleMaxWidth(for: .screen), 280)
        XCTAssertEqual(ConversationStyle.bubbleMaxWidth, 280, "the compact cap itself moved")
        XCTAssertEqual(ConversationStyle.bubbleMaxWidth(for: .screen), ConversationStyle.bubbleMaxWidth)
    }

    func testTheListPaddingsAreTheColumnsAndTheScreensOwn() {
        XCTAssertEqual(
            ConversationStyle.listPadding(for: .column), EdgeInsets(top: 24, leading: 40, bottom: 16, trailing: 40)
        )
        XCTAssertEqual(
            ConversationStyle.listPadding(for: .screen),
            EdgeInsets(
                top: ConversationStyle.listTopPadding, leading: ConversationStyle.listHorizontalPadding,
                bottom: ConversationStyle.listBottomPadding, trailing: ConversationStyle.listHorizontalPadding
            ),
            "the compact list's paddings changed"
        )
        XCTAssertEqual(
            ConversationStyle.listPadding(for: .screen), EdgeInsets(top: 16, leading: 16, bottom: 12, trailing: 16)
        )
    }

    func testTheColumnHeaderMatchesTheArtboard() {
        XCTAssertEqual(ConversationStyle.columnHeaderHeight, 64)
        XCTAssertEqual(ConversationStyle.columnHeaderPadding, EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 16))
        XCTAssertEqual(ConversationStyle.columnHeaderGap, 12)
        XCTAssertEqual(ConversationStyle.columnAvatarSize, 44)
        XCTAssertEqual(ConversationStyle.columnAvatarCornerRadius, 14)
        XCTAssertEqual(ConversationStyle.columnNameSize, 17)
        XCTAssertEqual(ConversationStyle.columnBorderWidth, 1)
        XCTAssertEqual(ConversationStyle.columnBorder, MsgrColor.raised)
        XCTAssertEqual(ConversationStyle.subtitle, MsgrColor.muted)
        XCTAssertEqual(ConversationStyle.subtitleSize, 13)
    }

    func testTheHeaderButtonsAre44PointNeutralFadeTilesThatDrawFlatWhenDisabled() {
        XCTAssertEqual(ConversationStyle.columnButtonSize, 44)
        XCTAssertGreaterThanOrEqual(ConversationStyle.columnButtonSize, ConversationStyle.minHitTarget)
        XCTAssertEqual(MsgrMetric.splitConversationButtonRadius, 15)
        XCTAssertEqual(ConversationStyle.columnButtonIconSize, 20)
        XCTAssertEqual(ConversationStyle.columnButtonFill.fill(isEnabled: true), .fade(MsgrColor.neutralFade))
        XCTAssertEqual(ConversationStyle.columnButtonFill.fill(isEnabled: false), .flat(MsgrColor.surface))
    }

    /// MSGR-32.3-IOS: the composer's "Return to send" hint (iPadMain.dc.html line 120).
    func testTheComposerReturnHintMatchesTheArtboard() {
        XCTAssertEqual(ConversationStyle.composerHintSize, 12)
        XCTAssertEqual(ConversationStyle.composerHintGap, 10)
        XCTAssertEqual(ConversationStyle.composerHintInk, MsgrColor.muted)
    }

    func testTheChromeDefaultsToTheCompactScreenWithNoChatInfoSwitch() {
        let chrome = ConversationChrome()
        XCTAssertEqual(chrome.layout, .screen)
        XCTAssertNil(chrome.chatInfo)
        XCTAssertEqual(ConversationChrome.screen.layout, .screen)
        XCTAssertEqual(EnvironmentValues().conversationChrome.layout, .screen, "an undressed screen is the compact one")
    }

    func testTheColumnChromeCarriesItsChatInfoSwitch() {
        let flag = Flag()
        let chrome = ConversationChrome.column(chatInfo: Binding(get: { flag.isOn }, set: { flag.isOn = $0 }))
        XCTAssertEqual(chrome.layout, .column)
        XCTAssertEqual(chrome.chatInfo?.wrappedValue, false)
        chrome.chatInfo?.wrappedValue = true
        XCTAssertTrue(flag.isOn, "the switch did not write through to its owner")
    }
}

/// A boolean the chat info binding reads and writes (a binding's closures are `Sendable`).
private final class Flag: @unchecked Sendable {
    var isOn = false
}
