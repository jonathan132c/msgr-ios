import MsgrDesign
import XCTest

/// MSGR-32.12-IOS: the Chats split view's tokens (`Tokens+SplitChats`) are design/msgr/iPadMain.dc.html's inline
/// values, one assertion per artboard value, so a drifting token fails here and not on a device. (No colour is added:
/// the split view reuses existing tokens, which `TokensSweepTests` keeps hex-free outside Tokens*.swift.)
final class TokensSplitChatsTests: XCTestCase {
    func testTheChatListColumnHeaderAndSearch() {
        XCTAssertEqual(MsgrMetric.splitChatsHeaderHeight, 56)
        XCTAssertEqual(MsgrMetric.splitChatsHeaderLeading, 12)
        XCTAssertEqual(MsgrMetric.splitChatsHeaderTrailing, 16)
        XCTAssertEqual(MsgrMetric.splitChatsHeaderGap, 8)
        XCTAssertEqual(MsgrMetric.splitChatsTitleSize, 28)
        XCTAssertEqual(MsgrMetric.splitChatsTitleTracking, -0.5)
        XCTAssertEqual(MsgrMetric.splitChatsNewMessageSize, 44)
        XCTAssertEqual(MsgrMetric.splitChatsNewMessageRadius, 15)
        XCTAssertEqual(MsgrMetric.splitChatsNewMessageIconSize, 22)
        XCTAssertEqual(MsgrMetric.splitChatsSearchTop, 6)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHorizontal, 16)
        XCTAssertEqual(MsgrMetric.splitChatsSearchBottom, 10)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHeight, 44)
        XCTAssertEqual(MsgrMetric.splitChatsSearchRadius, 14)
        XCTAssertEqual(MsgrMetric.splitChatsSearchPadding, 14)
        XCTAssertEqual(MsgrMetric.splitChatsSearchGap, 10)
        XCTAssertEqual(MsgrMetric.splitChatsSearchIconSize, 20)
    }

    func testTheListPaneRowsAndRequestBanner() {
        XCTAssertEqual(MsgrMetric.splitChatsListHorizontal, 8)
        XCTAssertEqual(MsgrMetric.splitChatsListBottom, 20)
        XCTAssertEqual(MsgrMetric.splitChatsRowGap, 2)
        XCTAssertEqual(MsgrMetric.splitChatsRowRadius, 18)
        XCTAssertEqual(MsgrMetric.splitChatsRowPadding, 12)
        XCTAssertEqual(MsgrMetric.splitChatsRequestHeight, 56)
        XCTAssertEqual(MsgrMetric.splitChatsRequestBottom, 4)
        XCTAssertEqual(MsgrMetric.splitChatsRequestPadding, 10)
        XCTAssertEqual(MsgrMetric.splitChatsRequestRadius, 16)
        XCTAssertEqual(MsgrMetric.splitChatsRequestIconTile, 40)
        XCTAssertEqual(MsgrMetric.splitChatsRequestIconRadius, 13)
        XCTAssertEqual(MsgrMetric.splitChatsRequestIconSize, 20)
        XCTAssertEqual(MsgrMetric.splitChatsRequestTextGap, 2)
        XCTAssertEqual(MsgrMetric.splitChatsRequestChevron, 18)
    }

    func testTheSidebarFoldersSection() {
        XCTAssertEqual(MsgrMetric.sidebarFoldersHeaderTop, 22)
        XCTAssertEqual(MsgrMetric.sidebarFoldersHeaderHorizontal, 12)
        XCTAssertEqual(MsgrMetric.sidebarFoldersHeaderBottom, 8)
        XCTAssertEqual(MsgrMetric.sidebarNewFolderTop, 4)
        XCTAssertEqual(MsgrMetric.sidebarNewFolderIconSize, 18)
        XCTAssertEqual(MsgrMetric.sidebarNewFolderBorderWidth, 1)
    }

    func testTheConversationColumn() {
        XCTAssertEqual(MsgrMetric.splitConversationHeaderHeight, 64)
        XCTAssertEqual(MsgrMetric.splitConversationHeaderLeading, 24)
        XCTAssertEqual(MsgrMetric.splitConversationHeaderTrailing, 16)
        XCTAssertEqual(MsgrMetric.splitConversationHeaderGap, 12)
        XCTAssertEqual(MsgrMetric.splitConversationAvatarSize, 44)
        XCTAssertEqual(MsgrMetric.splitConversationAvatarRadius, 14)
        XCTAssertEqual(MsgrMetric.splitConversationNameSize, 17)
        XCTAssertEqual(MsgrMetric.splitConversationButtonSize, 44)
        XCTAssertEqual(MsgrMetric.splitConversationButtonRadius, 15)
        XCTAssertEqual(MsgrMetric.splitConversationButtonIconSize, 20)
        XCTAssertEqual(MsgrMetric.splitConversationBorderWidth, 1)
        XCTAssertEqual(MsgrMetric.splitConversationListTop, 24)
        XCTAssertEqual(MsgrMetric.splitConversationListHorizontal, 40)
        XCTAssertEqual(MsgrMetric.splitConversationListBottom, 16)
        XCTAssertEqual(MsgrMetric.splitBubbleMaxWidth, 460)
    }

    /// MSGR-32.3-IOS: the ⌘F chip (iPadMain.dc.html line 72) and the composer's "Return to send" hint (line 120).
    func testTheKeyboardHints() {
        XCTAssertEqual(MsgrMetric.splitChatsSearchHintSize, 12)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHintVertical, 2)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHintHorizontal, 6)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHintRadius, 6)
        XCTAssertEqual(MsgrMetric.splitChatsSearchHintBorderWidth, 1)
        XCTAssertEqual(MsgrMetric.splitComposerHintSize, 12)
        XCTAssertEqual(MsgrMetric.splitComposerHintGap, 10)
    }

    func testEveryTouchTargetClearsTheMinimumAndTheCompactBubbleCapIsUntouched() {
        for size in [
            MsgrMetric.splitChatsNewMessageSize, MsgrMetric.splitChatsSearchHeight,
            MsgrMetric.splitConversationButtonSize, MsgrMetric.splitConversationAvatarSize,
        ] {
            XCTAssertGreaterThanOrEqual(size, MsgrMetric.minHitTarget)
        }
        XCTAssertEqual(MsgrMetric.bubbleMaxWidth, 280, "the compact bubble cap is not this ticket's to change")
    }
}
