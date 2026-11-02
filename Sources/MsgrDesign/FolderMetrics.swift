import CoreGraphics

/// The Chat folders screen's sizes (design/msgr/Folders.dc.html, MSGR-4.18-IOS) and the folder chip options menu's
/// (design/msgr/FolderMenu.dc.html, MSGR-4.16-IOS). Its header reuses the pushed
/// screen header (`navHeaderHeight`, `navTitleSize`, …) and its colors stay in Tokens.swift with the rest of the
/// palette; these live beside it only to keep that file within the length limit.
public extension MsgrMetric {
    /// Corner radius of the folders card (`border-radius: 20px`).
    static let folderCardCornerRadius: CGFloat = 20
    /// Height of a folder row, fixed or user (`height: 56px`; above `minHitTarget`).
    static let folderRowHeight: CGFloat = 56
    /// Leading padding of a fixed row (All chats, Unread) (`padding: 0 8px 0 16px`).
    static let folderFixedRowLeading: CGFloat = 16
    /// Trailing padding of a fixed row.
    static let folderFixedRowTrailing: CGFloat = 8
    /// Leading padding of a user-folder row, before its reorder handle (`padding: 0 4px 0 6px`).
    static let folderRowLeading: CGFloat = 6
    /// Trailing padding of a user-folder row, after its last button.
    static let folderRowTrailing: CGFloat = 4
    /// Gap between a user-folder row's handle, text and buttons (`gap: 4px`).
    static let folderRowGap: CGFloat = 4
    /// Gap between a row's name and its subtitle (`gap: 1px`).
    static let folderRowTextGap: CGFloat = 1
    /// Line spacing of the intro copy: `line-height: 1.45` over the 15 pt body, so 0.45 × 15.
    static let folderIntroLineSpacing: CGFloat = 6.75
    /// Height of the Create folder button (`height: 52px`).
    static let folderCreateHeight: CGFloat = 52
    /// Corner radius of the Create folder button (`border-radius: 18px`).
    static let folderCreateCornerRadius: CGFloat = 18
    /// Gap between the Create folder button's plus and its label (`gap: 8px`).
    static let folderCreateGap: CGFloat = 8

    // MARK: Delete folder sheet and the Undo toast (MSGR-4.15-IOS)

    /// Top corner radius of the Delete folder sheet (`border-radius: 28px 28px 0 0`).
    static let folderSheetCornerRadius: CGFloat = 28
    /// The sheet's padding (`padding: 24px 20px 32px 20px`; the sides are `screenPadding`).
    static let folderSheetTopPadding: CGFloat = 24
    static let folderSheetBottomPadding: CGFloat = 32
    /// Gap between the sheet's title, body and buttons (`gap: 14px`).
    static let folderSheetGap: CGFloat = 14
    /// The sheet's `h2` (Bricolage 700, `font-size: 22px`).
    static let folderSheetTitleSize: CGFloat = 22
    /// Height of Delete folder and Cancel (`height: 52px`).
    static let folderSheetButtonHeight: CGFloat = 52
    /// Corner radius of Delete folder and Cancel (`border-radius: 18px`).
    static let folderSheetButtonCornerRadius: CGFloat = 18
    /// Height of the Undo toast (`height: 52px`).
    static let folderToastHeight: CGFloat = 52
    /// Corner radius of the Undo toast (`border-radius: 16px`).
    static let folderToastCornerRadius: CGFloat = 16
    /// The toast's padding (`padding: 0 6px 0 16px`).
    static let folderToastLeading: CGFloat = 16
    static let folderToastTrailing: CGFloat = 6
    /// Gap between the toast's line and Undo (`gap: 12px`).
    static let folderToastGap: CGFloat = 12
    /// Undo's horizontal padding (`padding: 0 14px`); its height is `minHitTarget`.
    static let folderUndoPadding: CGFloat = 14

    // MARK: Folder chip options menu (design/msgr/FolderMenu.dc.html, MSGR-4.16-IOS)

    /// How long a user folder chip must be held before its options menu opens (the artboard's 500 ms timer).
    static let folderChipLongPress: Double = 0.5
    /// The chip's scale while it is held (`transform: scale(0.94)`).
    static let folderChipPressedScale: CGFloat = 0.94
    /// The press scale's animation (`transition: transform 160ms ease-out`).
    static let folderChipPressAnimation: Double = 0.16
    /// Width of the highlight ring around the chip whose menu is open (`box-shadow: 0 0 0 4px`).
    static let folderChipRingWidth: CGFloat = 4
    /// Gap between the chip's capsule and the menu below it (the chip ends at 212 px, the menu starts at 218 px).
    static let folderMenuChipGap: CGFloat = 6
    /// Width of the menu card (`width: 232px`).
    static let folderMenuWidth: CGFloat = 232
    /// Corner radius of the menu card (`border-radius: 20px`).
    static let folderMenuCornerRadius: CGFloat = 20
    /// The card's shadow: blur 40 px (SwiftUI's radius is half the CSS blur), 16 px down.
    static let folderMenuShadowRadius: CGFloat = 20
    static let folderMenuShadowY: CGFloat = 16
    /// The header's padding (`padding: 12px 16px 8px 16px`); the items share the 16 px sides.
    static let folderMenuHeaderTop: CGFloat = 12
    static let folderMenuHeaderBottom: CGFloat = 8
    static let folderMenuHorizontalPadding: CGFloat = 16
    /// Gap between the header's name and its chat count (`gap: 2px`).
    static let folderMenuHeaderGap: CGFloat = 2
    /// Height of a menu item (`height: 48px`; above `minHitTarget`).
    static let folderMenuItemHeight: CGFloat = 48
    /// Gap between an item's 18 px glyph and its label (`gap: 12px`).
    static let folderMenuItemGap: CGFloat = 12
    /// The chat list's Undo toast insets: 12 px from the sides and 12 px above the tab bar (`left: 12px; right: 12px;
    /// bottom: 92px` over the 80 px tab bar).
    static let folderMenuToastInset: CGFloat = 12
}
