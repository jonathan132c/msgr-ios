import SwiftUI

/// The iPad New message form sheet's geometry (MSGR-32.6-IOS, design/msgr/iPadNewMessage.dc.html): every value below is
/// that artboard's inline style. Colours reuse the existing tokens (`background` for `--bg`, `border` for `--line`,
/// `raised`, `surface`, `muted`, `text`, `neutralFade`, `avatarTints`), so no new hex is spelled here. Roles live in
/// the features' `NewMessageSheetStyle`.
public extension MsgrMetric {
    // MARK: Sheet

    /// The dialog `section` (`width: 540px; height: 660px; border-radius: 24px; border: 1px solid var(--line)`).
    static let newMessageSheetWidth: CGFloat = 540
    static let newMessageSheetHeight: CGFloat = 660
    static let newMessageSheetRadius: CGFloat = 24
    static let newMessageSheetBorderWidth: CGFloat = 1

    // MARK: Header

    /// The header grid (`96px 1fr 96px; height: 60px; padding: 0 8px; border-bottom: 1px solid var(--raised)`).
    static let newMessageHeaderHeight: CGFloat = 60
    static let newMessageHeaderSideColumn: CGFloat = 96
    static let newMessageHeaderPadding: CGFloat = 8
    static let newMessageHeaderBorderWidth: CGFloat = 1
    /// Cancel (`height: 44px; padding: 0 12px; border-radius: 14px`) and the title (`17px`, weight 600).
    static let newMessageCancelPadding: CGFloat = 12
    static let newMessageCancelRadius: CGFloat = 14
    static let newMessageTitleSize: CGFloat = 17

    // MARK: Search

    /// The search wrapper (`padding: 14px 16px 8px 16px`) and the field (44 pt, radius 14, padding 0 14, gap 10, a
    /// 20 pt icon).
    static let newMessageSearchTop: CGFloat = 14
    static let newMessageSearchHorizontal: CGFloat = 16
    static let newMessageSearchBottom: CGFloat = 8
    static let newMessageSearchHeight: CGFloat = 44
    static let newMessageSearchRadius: CGFloat = 14
    static let newMessageSearchPadding: CGFloat = 14
    static let newMessageSearchGap: CGFloat = 10
    static let newMessageSearchIconSize: CGFloat = 20

    // MARK: Pane

    /// The scrolling pane (`padding: 4px 8px 16px 8px`).
    static let newMessagePaneTop: CGFloat = 4
    static let newMessagePaneHorizontal: CGFloat = 8
    static let newMessagePaneBottom: CGFloat = 16

    // MARK: Rows

    /// An action or contact row (`height: 56px; padding: 0 10px; border-radius: 16px; gap: 12px`) with its 40 pt
    /// tile (radius 13, a 20 pt icon or 14 pt initials).
    static let newMessageRowHeight: CGFloat = 56
    static let newMessageRowPadding: CGFloat = 10
    static let newMessageRowRadius: CGFloat = 16
    static let newMessageRowGap: CGFloat = 12
    static let newMessageTileSize: CGFloat = 40
    static let newMessageTileRadius: CGFloat = 13
    static let newMessageTileIconSize: CGFloat = 20
    static let newMessageTileInitialsSize: CGFloat = 14

    // MARK: Text

    /// The section label (`margin: 12px 10px 6px 10px; font-size: 13px`).
    static let newMessageSectionSize: CGFloat = 13
    static let newMessageSectionTop: CGFloat = 12
    static let newMessageSectionHorizontal: CGFloat = 10
    static let newMessageSectionBottom: CGFloat = 6
    /// The empty-state paragraph (`margin: 8px 10px; font-size: 13px; line-height: 18px`).
    static let newMessageEmptySize: CGFloat = 13
    static let newMessageEmptyLineHeight: CGFloat = 18
    static let newMessageEmptyVertical: CGFloat = 8
    static let newMessageEmptyHorizontal: CGFloat = 10
}
