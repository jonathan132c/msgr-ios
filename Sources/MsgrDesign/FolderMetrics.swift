import CoreGraphics

/// The Chat folders screen's sizes (design/msgr/Folders.dc.html, MSGR-4.18-IOS). Its header reuses the pushed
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
}
