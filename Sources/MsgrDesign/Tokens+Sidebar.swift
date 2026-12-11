import SwiftUI

/// The regular-width shell's sidebar (MSGR-32.1-IOS, design/msgr/iPadMain.dc.html, the "Chats split view" artboard,
/// 1180 × 820): every value below is that artboard's inline style. Roles live in the shell's `SidebarStyle`.
public extension MsgrColor {
    /// The sidebar's fill, the artboard's `--surface-2` (dark `#131719`, light `#F1F3EE`). Deliberately its own token:
    /// the older `surface2` (dark `#1F262A`) predates this artboard and fills other surfaces.
    static let sidebarFill = Color(lightHex: 0xF1F3EE, darkHex: 0x131719)
}

/// Sidebar geometry from design/msgr/iPadMain.dc.html (MSGR-32.1-IOS).
public extension MsgrMetric {
    /// The sidebar column's width (`aside` `width: 248px`).
    static let sidebarWidth: CGFloat = 248
    /// The sidebar's padding (`padding: 8px 12px 20px 12px`).
    static let sidebarPaddingTop: CGFloat = 8
    static let sidebarPaddingTrailing: CGFloat = 12
    static let sidebarPaddingBottom: CGFloat = 20
    static let sidebarPaddingLeading: CGFloat = 12
    /// The trailing border (`border-right: 1px solid var(--raised)`).
    static let sidebarBorderWidth: CGFloat = 1
    /// Gap between the sidebar's rows (`gap: 2px`).
    static let sidebarRowGap: CGFloat = 2
    /// The profile row: 60 pt tall, 8 pt side padding, radius 16, a 40 pt avatar of radius 14, 10 pt gap, then a
    /// 10 pt spacer before the destinations.
    static let sidebarProfileRowHeight: CGFloat = 60
    static let sidebarProfileRowPadding: CGFloat = 8
    static let sidebarProfileRowRadius: CGFloat = 16
    static let sidebarProfileAvatarSize: CGFloat = 40
    static let sidebarProfileAvatarRadius: CGFloat = 14
    static let sidebarProfileSpacing: CGFloat = 10
    static let sidebarProfileTextSpacing: CGFloat = 1
    static let sidebarProfileGap: CGFloat = 10
    /// A destination row: 44 pt tall, 12 pt side padding, radius 14, a 20 pt icon 12 pt before its title.
    static let sidebarRowHeight: CGFloat = 44
    static let sidebarRowPadding: CGFloat = 12
    static let sidebarRowRadius: CGFloat = 14
    static let sidebarRowSpacing: CGFloat = 12
    static let sidebarRowIconSize: CGFloat = 20
    /// The content column's width (the artboard's chat-list `section`, `width: 340px`).
    static let splitContentColumnWidth: CGFloat = 340
    /// The narrowest detail column the split layout draws (MSGR-32.11-IOS; the artboard is 1180 pt wide and gives no
    /// minimum): the conversation composer's fixed row — 12 pt padding each side, three 44 pt controls, three 8 pt
    /// gaps — plus a 44 pt Message field. The iPad Pro 11-inch's 834 pt portrait width leaves 246 pt, so it keeps three
    /// columns; the unfolded iPhone Duo's 669 pt with the sidebar shown leaves 81 pt, so it does not.
    static let splitDetailMinWidth: CGFloat = 224
    /// The Hide / Show sidebar button: 44 × 44, radius 14, a 22 pt icon.
    static let sidebarToggleSize: CGFloat = 44
    static let sidebarToggleRadius: CGFloat = 14
    static let sidebarToggleIconSize: CGFloat = 22
}
