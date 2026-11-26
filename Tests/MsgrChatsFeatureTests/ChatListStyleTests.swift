@testable import MsgrChatsFeature
import MsgrDesign
import SwiftUI
import XCTest

/// AC6, the deterministic leg: the roles the acceptance criterion names resolve to the design's values. The simulator
/// leg (ChatListUITests) samples the same colors from a screenshot.
final class ChatListStyleTests: XCTestCase {
    private func assertColor(
        _ color: Color,
        _ hex: UInt32,
        _ role: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let resolved = color.resolve(in: MsgrAppearance.environment(.dark))
        let expected = [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { Float($0) / 255 }
        let actual = [resolved.red, resolved.green, resolved.blue]
        for (channel, (want, got)) in zip(["red", "green", "blue"], zip(expected, actual)) {
            XCTAssertEqual(got, want, accuracy: 0.5 / 255, "\(role) \(channel)", file: file, line: line)
        }
    }

    func testSearchFieldBackgroundIs1F262A() {
        assertColor(ChatListStyle.searchBackground, 0x1F262A, "searchBackground")
    }

    func testSelectedChipIsC8F169On111A00() {
        assertColor(ChatListStyle.selectedChipFill, 0xC8F169, "selectedChipFill")
        assertColor(ChatListStyle.selectedChipText, 0x111A00, "selectedChipText")
    }

    func testFabIs56PointsInTheAccent() {
        XCTAssertEqual(ChatListStyle.fabSize, 56)
        assertColor(ChatListStyle.fabFill, 0xC8F169, "fabFill")
    }

    func testTitleUsesTheDisplayFamily() {
        XCTAssertEqual(ChatListStyle.titleFamily, MsgrFont.display)
        XCTAssertEqual(ChatListStyle.titleFamily, "Bricolage Grotesque")
        XCTAssertEqual(ChatListStyle.titleSize, 32)
    }

    func testRowGeometryMatchesTheArtboard() {
        XCTAssertEqual(ChatListStyle.rowHeight, 68)
        XCTAssertEqual(ChatListStyle.avatarSize, 48)
        XCTAssertEqual(ChatListStyle.avatarCornerRadius, ChatListStyle.avatarSize / 2, "the avatar is a circle")
        XCTAssertEqual(ChatListStyle.nameSize, 16)
        XCTAssertEqual(ChatListStyle.searchCornerRadius, 16)
        XCTAssertGreaterThanOrEqual(ChatListStyle.minHitTarget, 44)
    }

    /// MSGR-2.7-IOS: the verified check is the header's accent check at the header's 16 pt.
    func testTheVerifiedCheckIsTheAccentAt16Points() {
        assertColor(ChatListStyle.verified, 0xC8F169, "verified")
        XCTAssertEqual(ChatListStyle.verifiedIconSize, 16)
        XCTAssertEqual(ChatListStyle.verifiedIconSize, MsgrMetric.verifiedIconSize)
    }

    /// MSGR-4.16-IOS: the folder chip menu's values (design/msgr/FolderMenu.dc.html) and the ticket's press timings.
    func testTheFolderChipMenuMatchesTheArtboard() {
        XCTAssertEqual(ChatListStyle.folderLongPressDuration, 0.5)
        XCTAssertEqual(ChatListStyle.folderChipPressedScale, 0.94)
        XCTAssertEqual(ChatListStyle.folderChipRingWidth, 4)
        XCTAssertEqual(ChatListStyle.folderMenuWidth, 232)
        XCTAssertEqual(ChatListStyle.folderMenuCornerRadius, 20)
        XCTAssertEqual(ChatListStyle.folderMenuItemHeight, 48)
        XCTAssertGreaterThanOrEqual(ChatListStyle.folderMenuItemHeight, ChatListStyle.minHitTarget)
        XCTAssertEqual(ChatListStyle.folderMenuChipGap, 6)
        XCTAssertEqual(ChatListStyle.folderMenuEdgeInset, ChatListStyle.screenPadding)
        XCTAssertEqual(ChatListStyle.folderMenuHeaderTop, 12)
        XCTAssertEqual(ChatListStyle.folderMenuHeaderBottom, 8)
        XCTAssertEqual(ChatListStyle.folderMenuHorizontalPadding, 16)
        XCTAssertEqual(ChatListStyle.folderMenuItemGap, 12)
        XCTAssertEqual(ChatListStyle.folderMenuIconSize, 18)
        XCTAssertEqual(ChatListStyle.folderMenuToastInset, 12)
        assertColor(ChatListStyle.folderMenuBackground, 0x1F262A, "menu card")
        assertColor(ChatListStyle.folderMenuSeparator, 0x2A3338, "menu separator")
        assertColor(ChatListStyle.folderMenuTitle, 0xEEF1EC, "menu title")
        assertColor(ChatListStyle.folderMenuMeta, 0x9BA7A6, "menu count")
        assertColor(ChatListStyle.folderMenuItemText, 0xEEF1EC, "menu item")
        assertColor(ChatListStyle.folderMenuDelete, 0xFFB199, "Delete folder")
        assertColor(ChatListStyle.folderMenuScrim, 0x050708, "menu scrim")
        assertOpacity(ChatListStyle.folderMenuScrim, 0.6, "menu scrim")
        assertColor(ChatListStyle.folderChipRing, 0xC8F169, "chip ring")
        assertOpacity(ChatListStyle.folderChipRing, 0.45, "chip ring")
        assertColor(ChatListStyle.folderMenuShadow, 0x000000, "menu shadow")
        assertOpacity(ChatListStyle.folderMenuShadow, 0.6, "menu shadow")
    }

    private func assertOpacity(_ color: Color, _ opacity: Float, _ role: String, line: UInt = #line) {
        let resolved = color.resolve(in: MsgrAppearance.environment(.dark))
        XCTAssertEqual(resolved.opacity, opacity, accuracy: 0.01, role, line: line)
    }

    func testAvatarTintsAreTheArtboardPairs() {
        let tints = MsgrColor.avatarTints
        XCTAssertEqual(tints.count, 5)
        assertColor(tints[0].background, 0x2B3A1C, "tint 0 background")
        assertColor(tints[0].foreground, 0xC8F169, "tint 0 foreground")
        assertColor(tints[3].foreground, 0x9BD3F5, "tint 3 foreground")
        assertColor(tints[4].foreground, 0xD8B4F5, "tint 4 foreground")
    }
}
