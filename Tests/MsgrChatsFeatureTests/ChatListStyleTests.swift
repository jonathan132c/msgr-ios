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

    /// MSGR-27.7-IOS: the selected chip, the unread badge and the New message button are the shared accent fade with
    /// `onAccent` (#061A2E) content; the tints, the unread time and the typing line stay the flat accent (#7DBDF8).
    func testSelectedChipIsTheAccentFadeWithOnAccentText() {
        XCTAssertEqual(ChatListStyle.selectedChipFill, MsgrColor.accentFade)
        XCTAssertEqual(ChatListStyle.badgeFill, MsgrColor.accentFade)
        assertColor(ChatListStyle.selectedChipText, 0x061A2E, "selectedChipText")
        assertColor(ChatListStyle.badgeText, 0x061A2E, "badgeText")
        for (role, color) in [
            ("accent", ChatListStyle.accent), ("unreadTime", ChatListStyle.unreadTime),
            ("typingText", ChatListStyle.typingText), ("foldersUndo", ChatListStyle.foldersUndo),
        ] {
            XCTAssertEqual(color, MsgrColor.accent, role)
            assertColor(color, 0x7DBDF8, role)
        }
    }

    /// MSGR-27.12-IOS: the header icon buttons, an unselected chip and the Delete folder sheet's Cancel are the shared
    /// neutral fade while enabled and their former flat token while disabled; the selected chip, rows, the search field
    /// and the menu card keep their own fills.
    func testSecondaryControlsAreTheNeutralFadeAndStayFlatWhileDisabled() {
        for (role, fill, flat) in [
            ("header button", ChatListStyle.headerButtonBackground, MsgrColor.surface),
            ("unselected chip", ChatListStyle.chipFill, MsgrColor.transparent),
            ("Delete folder Cancel", ChatListStyle.foldersCancelFill, MsgrColor.surface2),
        ] {
            XCTAssertEqual(fill.fill(isEnabled: true), .fade(MsgrColor.neutralFade), role)
            XCTAssertEqual(fill.fill(isEnabled: false), .flat(flat), role)
        }
        XCTAssertEqual(ChatListStyle.selectedChipFill, MsgrColor.accentFade)
        XCTAssertEqual(ChatListStyle.searchBackground, MsgrColor.surface2)
        XCTAssertEqual(ChatListStyle.folderMenuBackground, MsgrColor.surface2)
        XCTAssertEqual(ChatListStyle.requestBackground, MsgrColor.surface)
    }

    func testFabIs56PointsInTheAccent() {
        XCTAssertEqual(ChatListStyle.fabSize, 56)
        XCTAssertEqual(ChatListStyle.fabFill, MsgrColor.accentFade)
        assertColor(ChatListStyle.fabForeground, 0x061A2E, "fabForeground")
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

    @MainActor
    func testAvatarSealMatchesTheMainArtboard() {
        XCTAssertEqual(MsgrVerifiedBadge.avatarDiameter, 18)
        XCTAssertEqual(MsgrVerifiedBadge.avatarOverhang, 5)
    }

    /// MSGR-4.16-IOS: the folder chip menu's values (design/msgr/FolderMenu.dc.html) and the ticket's press timings.
    func testTheFolderChipMenuMatchesTheArtboard() {
        XCTAssertEqual(ChatListStyle.folderLongPressDuration, 0.5)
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
        // MSGR-27.8-IOS: destructive text on the menu card stays the FLAT warn, never the fade.
        XCTAssertEqual(ChatListStyle.folderMenuDelete, MsgrColor.warn)
        assertColor(ChatListStyle.folderMenuDelete, 0xFF6B6B, "Delete folder")
        assertColor(ChatListStyle.folderMenuScrim, 0x050708, "menu scrim")
        assertOpacity(ChatListStyle.folderMenuScrim, 0.6, "menu scrim")
        assertColor(ChatListStyle.folderChipRing, 0x7DBDF8, "chip ring")
        assertOpacity(ChatListStyle.folderChipRing, 0.45, "chip ring")
        assertColor(ChatListStyle.folderMenuShadow, 0x000000, "menu shadow")
        assertOpacity(ChatListStyle.folderMenuShadow, 0.6, "menu shadow")
    }

    /// MSGR-27.1-IOS: dark `raised` equals `surface2`, so a press on the folder menu card or the Undo toast would paint
    /// the card's own colour; those buttons hold `surface2PressFill`, which differs from both hosts in both themes.
    func testTheHeldFillShowsOnSurface2Hosts() {
        XCTAssertEqual(ChatListStyle.surface2PressFill, MsgrColor.border)
        assertColor(ChatListStyle.surface2PressFill, 0x2A3338, "surface2 press fill")
        for scheme in [ColorScheme.dark, .light] {
            let environment = MsgrAppearance.environment(scheme)
            let fill = ChatListStyle.surface2PressFill.resolve(in: environment)
            for (role, host) in [
                ("menu card", ChatListStyle.folderMenuBackground), ("Undo toast", ChatListStyle.foldersToastFill),
            ] {
                XCTAssertNotEqual(fill, host.resolve(in: environment), "\(role) \(scheme)")
            }
        }
    }

    private func assertOpacity(_ color: Color, _ opacity: Float, _ role: String, line: UInt = #line) {
        let resolved = color.resolve(in: MsgrAppearance.environment(.dark))
        XCTAssertEqual(resolved.opacity, opacity, accuracy: 0.01, role, line: line)
    }

    func testAvatarTintsAreTheArtboardPairs() {
        let tints = MsgrColor.avatarTints
        XCTAssertEqual(tints.count, 5)
        assertColor(tints[0].background, 0x2B3A1C, "tint 0 background")
        assertColor(tints[0].foreground, 0x7DBDF8, "tint 0 foreground")
        assertColor(tints[3].foreground, 0x9BD3F5, "tint 3 foreground")
        assertColor(tints[4].foreground, 0xD8B4F5, "tint 4 foreground")
    }
}
