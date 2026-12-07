import MsgrDesign
import SwiftUI

/// Every visual value the chat list draws with, by semantic role, each mapped to a MsgrDesign token
/// (design/msgr/Main.dc.html). Views read colors, faces and sizes ONLY through here, so a design-system swap is a
/// change to this one file (or to Tokens.swift), and `ChatListStyleTests` pins the values the acceptance criteria name.
/// No literal color or size is spelled here.
///
/// Deliberate deviations from the artboard, following the ticket: the search field sits on `surface2` (the artboard
/// draws `surface`) with radius 16, and avatars are circles (the artboard draws 16 pt rounded squares).
enum ChatListStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let headerHeight = MsgrMetric.headerHeight
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Title and header buttons

    /// The title's family (it renders through `MsgrScreenTitle` in `MsgrFont.displayBold`).
    static let titleFamily = MsgrFont.display
    /// MSGR-27.12-IOS: the header icon buttons (Camera, More options) fill with the shared neutral fade; a disabled
    /// one keeps its flat `surface`.
    static let headerButtonBackground = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let headerButtonForeground = MsgrColor.text
    static let headerButtonSize = MsgrMetric.headerButtonSize
    static let headerButtonCornerRadius = MsgrMetric.headerButtonCornerRadius
    static let iconSize = MsgrMetric.iconSize

    // MARK: Search

    static let searchBackground = MsgrColor.surface2
    static let searchPlaceholder = MsgrColor.muted
    static let searchText = MsgrColor.text
    static let searchHeight = MsgrMetric.searchFieldHeight
    static let searchCornerRadius = MsgrMetric.searchCornerRadius

    // MARK: Chips

    /// The flat accent for tints (the sheets' controls) and accent text; never a fill.
    static let accent = MsgrColor.accent
    /// A sheet's text action while it is disabled (New message's Find, Open and Create group; MSGR-27.1-IOS).
    static let disabledAction = MsgrColor.muted
    /// MSGR-27.7-IOS: the sheets' switches (New group's Admin approval) are the shared accent-fade switch.
    static let switchStyle = MsgrAccentSwitchStyle()
    /// MSGR-27.7-IOS: the selected chip is filled with the shared accent fade.
    static let selectedChipFill = MsgrColor.accentFade
    static let selectedChipText = MsgrColor.onAccent
    /// MSGR-27.12-IOS: an unselected chip fills with the shared neutral fade under its `chipBorder` outline (a disabled
    /// one stays unfilled); the selected chip keeps `selectedChipFill`.
    static let chipFill = MsgrNeutralFill(disabled: MsgrColor.transparent)
    static let chipText = MsgrColor.text
    static let chipBorder = MsgrColor.border
    static let chipHeight = MsgrMetric.chipHeight
    static let chipCornerRadius = MsgrMetric.chipCornerRadius
    static let chipSpacing = MsgrMetric.chipSpacing

    // MARK: Message-request row

    static let requestBackground = MsgrColor.surface
    static let requestIconBackground = MsgrColor.border
    static let requestTitle = MsgrColor.text
    static let requestSubtitle = MsgrColor.muted
    static let requestRowHeight = MsgrMetric.requestRowHeight
    static let requestCornerRadius = MsgrMetric.requestRowCornerRadius
    static let requestIconSize = MsgrMetric.requestIconSize
    static let requestIconCornerRadius = MsgrMetric.requestIconCornerRadius

    // MARK: Conversation rows

    static let rowHeight = MsgrMetric.rowHeight
    static let rowSpacing = MsgrMetric.rowSpacing
    static let avatarSize = MsgrMetric.avatarSize
    static let avatarCornerRadius = MsgrMetric.avatarCornerRadius
    static let noteToSelfTint = MsgrAvatarTint(background: MsgrColor.surface2, foreground: MsgrColor.text)
    static let name = MsgrColor.text
    static let preview = MsgrColor.muted
    static let time = MsgrColor.muted
    static let unreadTime = MsgrColor.accent
    /// MSGR-31.14-IOS: the outgoing tick before the preview — muted while sending, sent or delivered, accent once read.
    static let tick = MsgrColor.muted
    static let readTick = MsgrColor.accent
    static let tickSize = MsgrMetric.smallIconSize
    /// MSGR-27.7-IOS: the unread badge is filled with the shared accent fade.
    static let badgeFill = MsgrColor.accentFade
    static let badgeText = MsgrColor.onAccent
    static let badgeSize = MsgrMetric.badgeSize

    // MARK: Typing in the chat list (design/msgr/ChatListTyping.dc.html, MSGR-22.4-IOS)

    /// The typing line replacing the preview: accent text at 15 pt weight 500 (`.row-typing`).
    static let typingText = MsgrColor.accent
    /// The three dots: 4 pt circles, radius 2, 3 pt apart, rising 3 pt on the bounce. MSGR-27.7-IOS: filled with the
    /// accent fade like every other accent-filled surface (they are no progress bar or timer).
    static let typingDot = MsgrColor.accentFade
    static let typingDotSize = MsgrMetric.chatListTypingDotSize
    static let typingDotRadius = MsgrMetric.chatListTypingDotRadius
    static let typingDotGap = MsgrMetric.chatListTypingDotGap
    static let typingDotRise = MsgrMetric.chatListTypingDotRise
    /// The preview ↔ typing swap starts this far below its place (`swap-in`).
    static let typingSwapOffset = MsgrMetric.chatListTypingSwapOffset

    /// The typing line's face (Hanken 500, 15 pt).
    static var typingFont: Font {
        MsgrFont.scaled(MsgrFont.bodyMedium, size: bodySize)
    }

    // MARK: Floating New message button

    /// MSGR-27.7-IOS: the New message button is filled with the shared accent fade.
    static let fabFill = MsgrColor.accentFade
    static let fabForeground = MsgrColor.onAccent
    static let fabSize = MsgrMetric.fabSize
    static let fabCornerRadius = MsgrMetric.fabCornerRadius
    static let fabBottomInset = MsgrMetric.fabBottomInset

    // MARK: Spacing

    static let sectionSpacing = MsgrMetric.sectionSpacing
    static let chipRowBottomSpacing = MsgrMetric.chipRowBottomSpacing
    static let chipHorizontalPadding = MsgrMetric.chipHorizontalPadding
    static let searchHorizontalPadding = MsgrMetric.searchHorizontalPadding
    static let searchIconSpacing = MsgrMetric.searchIconSpacing
    static let searchIconSize = MsgrMetric.searchIconSize
    static let headerButtonSpacing = MsgrMetric.headerButtonSpacing
    static let requestRowInset = MsgrMetric.requestRowInset
    static let requestRowPadding = MsgrMetric.requestRowPadding
    static let requestRowBottomSpacing = MsgrMetric.requestRowBottomSpacing
    static let smallIconSize = MsgrMetric.smallIconSize
    static let fabIconSize = MsgrMetric.fabIconSize
    static let rowTextSpacing = MsgrMetric.rowTextSpacing
    static let badgePadding = MsgrMetric.badgePadding
    static let requestTextSpacing = MsgrMetric.requestTextSpacing
    static let chevronSize = MsgrMetric.chevronSize
    static let hairline = MsgrMetric.hairline
    static let dashLength = MsgrMetric.dashLength
    /// How far a chip's 44 pt hit area overhangs its 36 pt capsule, above and below.
    static let chipHitSlop = (minHitTarget - chipHeight) / 2

    // MARK: Chat folders (design/msgr/Folders.dc.html, MSGR-4.18-IOS)

    /// The pushed screen's 52 pt header: Back to chats and the title, inset 8 pt, 4 pt apart (the Privacy header).
    static let foldersHeaderHeight = MsgrMetric.navHeaderHeight
    static let foldersHeaderInset = MsgrMetric.navHeaderInset
    static let foldersHeaderGap = MsgrMetric.navHeaderGap
    /// The "Chat folders" title: the display family (`titleFamily`) in its bold face at 26 pt, tracked -0.3.
    static let foldersTitleFace = MsgrFont.displayBold
    static let foldersTitleSize = MsgrMetric.navTitleSize
    static let foldersTitleTracking = MsgrMetric.navTitleTracking
    /// The intro copy: muted body text at line-height 1.45.
    static let foldersIntro = MsgrColor.muted
    static let foldersIntroLineSpacing = MsgrMetric.folderIntroLineSpacing
    /// The folders card and its rows.
    static let foldersCard = MsgrColor.surface
    static let foldersCardCornerRadius = MsgrMetric.folderCardCornerRadius
    /// A row's 1 px bottom border is the screen background showing through.
    static let foldersRowSeparator = MsgrColor.background
    static let foldersRowHeight = MsgrMetric.folderRowHeight
    static let foldersFixedRowLeading = MsgrMetric.folderFixedRowLeading
    static let foldersFixedRowTrailing = MsgrMetric.folderFixedRowTrailing
    static let foldersRowLeading = MsgrMetric.folderRowLeading
    static let foldersRowTrailing = MsgrMetric.folderRowTrailing
    static let foldersRowGap = MsgrMetric.folderRowGap
    static let foldersRowTextGap = MsgrMetric.folderRowTextGap
    static let foldersRowName = MsgrColor.text
    static let foldersRowDetail = MsgrColor.muted
    /// The drag handle (six dots) and the Edit pencil, each in a 44 pt square (the artboard draws the handle 36 pt
    /// wide; the ticket asks every action to clear 44 pt).
    static let foldersHandle = MsgrColor.reorderHandle
    static let foldersEdit = MsgrColor.text
    static let foldersActionIconSize = MsgrMetric.smallIconSize
    /// Create folder: a 52 pt dashed `border` button with accent text and a plus.
    static let foldersCreateText = MsgrColor.accent
    static let foldersCreateBorder = MsgrColor.border
    static let foldersCreateHeight = MsgrMetric.folderCreateHeight
    static let foldersCreateCornerRadius = MsgrMetric.folderCreateCornerRadius
    static let foldersCreateGap = MsgrMetric.folderCreateGap
    /// No fill: the list rows outside the card (the intro, Create folder) sit on the screen background.
    static let foldersClear = MsgrColor.transparent
    /// The chip row's Edit folders button (it replaced New folder): the dashed circle in the muted glyph color.
    static let editFoldersForeground = MsgrColor.muted

    // MARK: Delete folder and Undo (design/msgr/Folders.dc.html, MSGR-4.15-IOS)

    /// A user folder's Delete <name> trash glyph, in its 44 pt square.
    static let foldersDelete = MsgrColor.warn
    /// The confirmation sheet: on `surface` over the dimmed screen, rounded 28 pt at the top.
    static let foldersSheetScrim = MsgrColor.scrim
    static let foldersSheetBackground = MsgrColor.surface
    static let foldersSheetCornerRadius = MsgrMetric.folderSheetCornerRadius
    static let foldersSheetTopPadding = MsgrMetric.folderSheetTopPadding
    static let foldersSheetBottomPadding = MsgrMetric.folderSheetBottomPadding
    static let foldersSheetGap = MsgrMetric.folderSheetGap
    static let foldersSheetTitle = MsgrColor.text
    static let foldersSheetTitleFace = MsgrFont.displayBold
    static let foldersSheetTitleSize = MsgrMetric.folderSheetTitleSize
    static let foldersSheetBody = MsgrColor.muted
    /// Delete folder: the shared warn fade, `onWarn` (white) text (MSGR-27.8-IOS); Cancel: the shared neutral fade
    /// (MSGR-27.12-IOS; flat `surface2` while disabled), `text`. Both 52 pt, radius 18.
    static let foldersConfirmFill = MsgrColor.warnFade
    static let foldersConfirmText = MsgrColor.onWarn
    static let foldersCancelFill = MsgrNeutralFill(disabled: MsgrColor.surface2)
    static let foldersCancelText = MsgrColor.text
    static let foldersSheetButtonHeight = MsgrMetric.folderSheetButtonHeight
    static let foldersSheetButtonCornerRadius = MsgrMetric.folderSheetButtonCornerRadius
    /// The Undo toast: a 52 pt `surface2` bar, `text` line, accent Undo.
    static let foldersToastFill = MsgrColor.surface2
    static let foldersToastText = MsgrColor.text
    static let foldersUndo = MsgrColor.accent
    /// The held fill of a button on a `surface2` host (the Undo toast, the folder menu card): `raised` is the same dark
    /// colour as `surface2`, so these use MsgrDesign's `surface2PressFill`, which shows against the card in both
    /// themes.
    static let surface2PressFill = MsgrColor.surface2PressFill
    static let foldersToastHeight = MsgrMetric.folderToastHeight
    static let foldersToastCornerRadius = MsgrMetric.folderToastCornerRadius
    static let foldersToastLeading = MsgrMetric.folderToastLeading
    static let foldersToastTrailing = MsgrMetric.folderToastTrailing
    static let foldersToastGap = MsgrMetric.folderToastGap
    static let foldersUndoPadding = MsgrMetric.folderUndoPadding

    // MARK: Folder chip menu (design/msgr/FolderMenu.dc.html, MSGR-4.16-IOS)

    /// A user folder chip: held for 0.5 s it opens its menu; while its menu is open it
    /// keeps a 4 pt `accent` ring at 45 %.
    static let folderLongPressDuration = MsgrMetric.folderChipLongPress
    static let folderChipRing = MsgrColor.chipRing
    static let folderChipRingWidth = MsgrMetric.folderChipRingWidth
    /// The dim behind the menu (lighter than the Delete folder sheet's `scrim`).
    static let folderMenuScrim = MsgrColor.menuScrim
    /// The 232 pt `surface2` card, rounded 20 pt, 6 pt below the chip and kept `screenPadding` inside the edges.
    static let folderMenuBackground = MsgrColor.surface2
    static let folderMenuShadow = MsgrColor.menuShadow
    static let folderMenuShadowRadius = MsgrMetric.folderMenuShadowRadius
    static let folderMenuShadowY = MsgrMetric.folderMenuShadowY
    static let folderMenuWidth = MsgrMetric.folderMenuWidth
    static let folderMenuCornerRadius = MsgrMetric.folderMenuCornerRadius
    static let folderMenuChipGap = MsgrMetric.folderMenuChipGap
    static let folderMenuEdgeInset = MsgrMetric.screenPadding
    /// The header: the folder's name (`text`, semibold) over its count (`muted`, caption), 1 px `border` below.
    static let folderMenuTitle = MsgrColor.text
    static let folderMenuMeta = MsgrColor.muted
    static let folderMenuSeparator = MsgrColor.border
    static let folderMenuHeaderTop = MsgrMetric.folderMenuHeaderTop
    static let folderMenuHeaderBottom = MsgrMetric.folderMenuHeaderBottom
    static let folderMenuHeaderGap = MsgrMetric.folderMenuHeaderGap
    static let folderMenuHorizontalPadding = MsgrMetric.folderMenuHorizontalPadding
    /// The items: 48 pt, an 18 pt glyph 12 pt before the label; Delete folder is `warn`, semibold, with a 1 px
    /// `border` above it.
    static let folderMenuItemText = MsgrColor.text
    static let folderMenuDelete = MsgrColor.warn
    static let folderMenuItemHeight = MsgrMetric.folderMenuItemHeight
    static let folderMenuItemGap = MsgrMetric.folderMenuItemGap
    static let folderMenuIconSize = MsgrMetric.smallIconSize
    /// The chat list's Undo toast (the Folders toast's bar) sits 12 pt from the sides and above the tab bar.
    static let folderMenuToastInset = MsgrMetric.folderMenuToastInset

    // MARK: Type

    static let titleSize = MsgrMetric.titleSize
    static let bodySize = MsgrMetric.bodySize
    static let nameSize = MsgrMetric.rowNameSize
    static let captionSize = MsgrMetric.captionSize
    static let errorText = MsgrColor.warn

    static func tint(for row: ChatRow) -> MsgrAvatarTint {
        if row.isNoteToSelf {
            return noteToSelfTint
        }
        let tints = MsgrColor.avatarTints
        return tints[row.tintIndex % tints.count]
    }

    /// Body copy (Hanken 400).
    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: bodySize)
    }

    /// Emphasised body copy (Hanken 600): chip labels, the request title, avatar initials.
    static var bodySemiBoldFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: bodySize)
    }

    /// A conversation's name (Hanken 600, 16 pt).
    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: nameSize)
    }

    /// Row times and the request subtitle (Hanken 400, 13 pt).
    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: captionSize)
    }

    /// The unread badge's count (Hanken 600, 13 pt).
    static var badgeFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: captionSize)
    }

    /// The Chat folders title (Bricolage 700, 26 pt).
    static var foldersTitleFont: Font {
        MsgrFont.scaled(foldersTitleFace, size: foldersTitleSize)
    }

    /// The Delete folder sheet's title (Bricolage 700, 22 pt).
    static var foldersSheetTitleFont: Font {
        MsgrFont.scaled(foldersSheetTitleFace, size: foldersSheetTitleSize)
    }
}
