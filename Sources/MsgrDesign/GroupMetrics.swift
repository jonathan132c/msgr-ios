import CoreGraphics

/// The Group info screen's sizes (design/msgr/Group.dc.html, MSGR-6.3-IOS). Its colors stay in Tokens.swift with the
/// rest of the palette; these live beside it only to keep that file within the length limit.
public extension MsgrMetric {
    /// Gap between the screen's blocks (the artboard's column `gap: 10px`).
    static let groupScreenGap: CGFloat = 10
    /// Height of the header row (Back, Edit).
    static let groupHeaderHeight: CGFloat = 44
    /// Horizontal padding inside the Edit button (`padding: 0 12px`).
    static let groupEditPadding: CGFloat = 12
    /// Side of the group's initials avatar: the ticket's 72 pt (the artboard draws 68).
    static let groupAvatarSize: CGFloat = 72
    /// Corner radius of that avatar (`border-radius: 22px`).
    static let groupAvatarCornerRadius: CGFloat = 22
    /// The avatar's initials (Bricolage 700, `font-size: 24px`).
    static let groupAvatarTextSize: CGFloat = 24
    /// Gap between the avatar and the name block (`gap: 14px`).
    static let groupHeroGap: CGFloat = 14
    /// Gap between the name and the member line (`gap: 2px`).
    static let groupHeroLineGap: CGFloat = 2
    /// Height of an action tile (Call, Mentions, Search, Poll; `height: 60px`).
    static let groupActionHeight: CGFloat = 60
    /// Gap between the action tiles (`gap: 8px`).
    static let groupActionGap: CGFloat = 8
    /// Gap between an action tile's icon and label (`gap: 4px`).
    static let groupActionInnerGap: CGFloat = 4
    /// Top padding of the action row (`padding: 4px 20px 0`).
    static let groupActionTopPadding: CGFloat = 4
    /// Side of an action tile's or a card row's icon (`20px`).
    static let groupIconSize: CGFloat = 20
    /// Corner radius of the tiles, cards and Leave group (`border-radius: 16px`).
    static let groupCardCornerRadius: CGFloat = 16
    /// Height of a section header (`h2`, `height: 28px`).
    static let groupSectionHeaderHeight: CGFloat = 28
    /// Height of a permission row (`height: 48px`).
    static let groupPermissionRowHeight: CGFloat = 48
    /// Horizontal padding inside a card row (`padding: 0 14px`).
    static let groupRowPadding: CGFloat = 14
    /// Height of a member row (`height: 56px`).
    static let groupMemberRowHeight: CGFloat = 56
    /// Side of a member's initials avatar (`40px`).
    static let groupMemberAvatarSize: CGFloat = 40
    /// Corner radius of a member's avatar (`border-radius: 13px`).
    static let groupMemberAvatarCornerRadius: CGFloat = 13
    /// Gap between a member's name and role line (`gap: 1px`).
    static let groupMemberLineGap: CGFloat = 1
    /// Height of the Admin badge (`height: 24px`).
    static let groupBadgeHeight: CGFloat = 24
    /// Horizontal padding inside the Admin badge (`padding: 0 10px`).
    static let groupBadgePadding: CGFloat = 10
    /// Corner radius of the Admin badge (`border-radius: 12px`).
    static let groupBadgeCornerRadius: CGFloat = 12
    /// Height of the Leave group button (`height: 48px`).
    static let groupLeaveHeight: CGFloat = 48
    /// Bottom margin under Leave group (`margin-bottom: 24px`).
    static let groupLeaveBottomPadding: CGFloat = 24
}
