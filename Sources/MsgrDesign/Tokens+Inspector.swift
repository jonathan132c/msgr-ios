import SwiftUI

/// The iPad group / contact info inspector's geometry (MSGR-32.5-IOS, design/msgr/iPadGroupInfo.dc.html, 1180 × 820):
/// every value below is that artboard's inline style. Colours reuse the existing tokens (`surface2`, `raised`,
/// `surface`, `neutralFade`, `accentFade`, `onAccent`, `warnTint`, `warn`, `muted`, `text`, `timerInactiveRing` for the
/// artboard's `--line-strong`), so no hex is spelled here. Roles live in `ConversationInspectorStyle`.
public extension MsgrMetric {
    // MARK: Layout

    /// The inspector `aside` (`width: 360px`) and the chat list column beside it (`width: 320px`, it narrows from 340).
    static let inspectorWidth: CGFloat = 360
    static let inspectorChatListWidth: CGFloat = 320
    /// The inspector's leading border (`border-left: 1px solid var(--raised)`).
    static let inspectorBorderWidth: CGFloat = 1

    // MARK: Header

    /// `height: 56px; padding: 0 12px 0 20px`; the title is 17 pt / 600.
    static let inspectorHeaderHeight: CGFloat = 56
    static let inspectorHeaderLeading: CGFloat = 20
    static let inspectorHeaderTrailing: CGFloat = 12
    static let inspectorTitleSize: CGFloat = 17
    /// The Close button (44 pt, radius 14, a 20 pt glyph).
    static let inspectorCloseSize: CGFloat = 44
    static let inspectorCloseRadius: CGFloat = 14
    static let inspectorCloseIconSize: CGFloat = 20

    // MARK: Pane and hero

    /// The scrolling pane (`gap: 16px; padding: 4px 16px 20px 16px`).
    static let inspectorPaneTop: CGFloat = 4
    static let inspectorPaneHorizontal: CGFloat = 16
    static let inspectorPaneBottom: CGFloat = 20
    static let inspectorPaneGap: CGFloat = 16
    /// The hero (`gap: 6px`): an 80 pt tile of radius 26 with 26 pt initials, the name (24 pt, 4 pt above), the 13 pt
    /// caption.
    static let inspectorHeroGap: CGFloat = 6
    static let inspectorHeroAvatarSize: CGFloat = 80
    static let inspectorHeroAvatarRadius: CGFloat = 26
    static let inspectorHeroInitialsSize: CGFloat = 26
    static let inspectorHeroNameTop: CGFloat = 4
    static let inspectorHeroNameSize: CGFloat = 24
    static let inspectorCaptionSize: CGFloat = 13

    // MARK: Action grid

    /// Four columns (`gap: 8px`), each tile 64 pt tall of radius 16 with a 4 pt gap, a 20 pt icon and a 13 pt label.
    static let inspectorActionColumns = 4
    static let inspectorActionGap: CGFloat = 8
    static let inspectorActionHeight: CGFloat = 64
    static let inspectorActionRadius: CGFloat = 16
    static let inspectorActionInnerGap: CGFloat = 4
    static let inspectorActionIconSize: CGFloat = 20

    // MARK: Cards

    /// A card (radius 18) of 52 pt rows (`padding: 0 14px; gap: 12px`), a 20 pt icon, and a divider inset 46 pt.
    static let inspectorCardRadius: CGFloat = 18
    static let inspectorRowHeight: CGFloat = 52
    static let inspectorRowPadding: CGFloat = 14
    static let inspectorRowGap: CGFloat = 12
    static let inspectorRowIconSize: CGFloat = 20
    static let inspectorDividerInset: CGFloat = 46
    static let inspectorDividerHeight: CGFloat = 1

    // MARK: Members

    /// The members header (`padding: 0 4px`; See all keeps a 44 pt hit area), 56 pt member rows with a 36 pt tile of
    /// radius 12 (13 pt initials), and the Add members tile's 18 pt plus inside a 1 pt dashed border.
    static let inspectorMembersHeaderPadding: CGFloat = 4
    static let inspectorMemberRowHeight: CGFloat = 56
    static let inspectorMemberAvatarSize: CGFloat = 36
    static let inspectorMemberAvatarRadius: CGFloat = 12
    static let inspectorMemberInitialsSize: CGFloat = 13
    static let inspectorAddIconSize: CGFloat = 18
    static let inspectorAddBorderWidth: CGFloat = 1
    static let inspectorAddDash: CGFloat = 3
    /// How many members the inspector previews before See all (the artboard draws three).
    static let inspectorMembersPreviewCount = 3

    // MARK: Leave group

    /// `height: 48px; border-radius: 16px`.
    static let inspectorLeaveHeight: CGFloat = 48
    static let inspectorLeaveRadius: CGFloat = 16
}
