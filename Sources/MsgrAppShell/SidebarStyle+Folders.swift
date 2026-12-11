import MsgrDesign
import SwiftUI

/// The sidebar's Folders section (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html, the "Chats split view" artboard): a
/// "Folders" header (13 pt, semibold, muted, padding 22 / 12 / 8 / 12), one 44 pt row per folder — a folder icon, its
/// name and its muted count, the selected one on `--surface` in the 600 weight — and a dashed 44 pt "New folder" row.
/// The rows reuse `SidebarStyle`'s destination-row geometry (44 pt, 12 pt padding, radius 14, a 20 pt icon 12 pt before
/// the title); every value maps only to MsgrDesign tokens, in this one place.
extension SidebarStyle {
    static let foldersTitle = "Folders"
    static let foldersHeaderPadding = EdgeInsets(
        top: MsgrMetric.sidebarFoldersHeaderTop, leading: MsgrMetric.sidebarFoldersHeaderHorizontal,
        bottom: MsgrMetric.sidebarFoldersHeaderBottom, trailing: MsgrMetric.sidebarFoldersHeaderHorizontal
    )
    static let foldersHeaderFont = MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.captionSize)
    static let foldersHeaderInk = MsgrColor.muted

    /// A folder row: the folder glyph, and the chat count at 13 pt in the muted ink.
    static let folderSymbol = "folder"
    static let folderCountFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.captionSize)
    static let folderCountInk = MsgrColor.muted

    /// The New folder row: a muted label and 18 pt plus on a transparent row with a 1 pt dashed `border` outline,
    /// 4 pt below the last folder.
    static let newFolderTitle = "New folder"
    static let newFolderSymbol = "plus"
    static let newFolderInk = MsgrColor.muted
    static let newFolderIconSize = MsgrMetric.sidebarNewFolderIconSize
    static let newFolderTop = MsgrMetric.sidebarNewFolderTop
    static let newFolderBorder = MsgrColor.border
    static let newFolderBorderWidth = MsgrMetric.sidebarNewFolderBorderWidth
    static let newFolderDash = MsgrMetric.dashLength

    static func folderCountLabel(_ count: Int) -> String {
        count == 1 ? "1 chat" : "\(count) chats"
    }
}
