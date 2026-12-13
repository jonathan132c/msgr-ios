import MsgrDesign
import SwiftUI

/// Every visual value the Group info screen draws with (design/msgr/Group.dc.html, MSGR-6.3-IOS), mapped to MsgrDesign
/// tokens only — no literal color or size is spelled here, so a design-system swap is a change to this file or to
/// Tokens.swift / GroupMetrics.swift. `GroupInfoStyleTests` pins the values the artboard draws.
public enum GroupInfoStyle {
    // MARK: Screen

    public static let screenBackground = MsgrColor.background
    public static let screenPadding = MsgrMetric.screenPadding
    public static let screenGap = MsgrMetric.groupScreenGap
    public static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header (Back, Edit)

    public static let headerHeight = MsgrMetric.groupHeaderHeight
    public static let headerInset = MsgrMetric.navHeaderInset
    public static let headerForeground = MsgrColor.text
    public static let backIconSize = MsgrMetric.iconSize
    /// The Edit button's text (the flat accent, weight 600).
    public static let editForeground = MsgrColor.accent

    /// Save's text: the accent while enabled, muted while disabled (`MsgrPressStyle` neither tints nor dims).
    public static func editActionForeground(isEnabled: Bool) -> Color {
        isEnabled ? editForeground : MsgrColor.muted
    }

    public static let editPadding = MsgrMetric.groupEditPadding
    /// MSGR-27.7-IOS: the invite-link and Admin approval switches are the shared accent-fade switch.
    public static let switchStyle = MsgrAccentSwitchStyle()

    // MARK: Hero (avatar, name, member line)

    public static let avatarSize = MsgrMetric.groupAvatarSize
    public static let avatarCornerRadius = MsgrMetric.groupAvatarCornerRadius
    public static let avatarTextSize = MsgrMetric.groupAvatarTextSize
    public static let heroGap = MsgrMetric.groupHeroGap
    public static let heroLineGap = MsgrMetric.groupHeroLineGap
    public static let name = MsgrColor.text
    public static let nameSize = MsgrMetric.navTitleSize
    public static let nameTracking = MsgrMetric.navTitleTracking
    public static let memberLine = MsgrColor.muted
    public static let memberLineSize = MsgrMetric.bodySize

    /// The group avatar's tint (the artboard's `#3A2A1C` / `#FFB199` for Tenants Union).
    public static func tint(index: Int) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[((index % tints.count) + tints.count) % tints.count]
    }

    // MARK: Action row

    public static let actionHeight = MsgrMetric.groupActionHeight
    public static let actionGap = MsgrMetric.groupActionGap
    public static let actionInnerGap = MsgrMetric.groupActionInnerGap
    public static let actionTopPadding = MsgrMetric.groupActionTopPadding
    /// MSGR-27.12-IOS: the action shortcuts on the shared neutral fade (flat `surface` while disabled).
    public static let actionFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    public static let actionForeground = MsgrColor.text
    public static let actionLabelSize = MsgrMetric.captionSize
    public static let iconSize = MsgrMetric.groupIconSize

    // MARK: Sections and cards

    public static let sectionHeader = MsgrColor.muted
    public static let sectionHeaderHeight = MsgrMetric.groupSectionHeaderHeight
    public static let sectionHeaderSize = MsgrMetric.settingsSectionHeaderSize
    public static let sectionHeaderTracking = MsgrMetric.settingsSectionHeaderTracking
    public static let cardFill = MsgrColor.surface
    public static let cardCornerRadius = MsgrMetric.groupCardCornerRadius
    /// The 1 px rule between card rows (`border-bottom: 1px solid #0F1315`, the screen background).
    public static let rowDivider = MsgrColor.background
    public static let rowDividerHeight = MsgrMetric.hairline
    public static let rowPadding = MsgrMetric.groupRowPadding
    public static let rowGap = MsgrMetric.settingsRowGap
    public static let permissionRowHeight = MsgrMetric.groupPermissionRowHeight
    /// The Invite link and Disappearing messages rows (`height: 52px`).
    public static let linkRowHeight = MsgrMetric.settingsRowHeight
    public static let rowLabel = MsgrColor.text
    /// MSGR-33.10-IOS: a disabled row's title (a member's Require screenshot blocking): the muted colour, since the
    /// shared switch style neither tints nor dims.
    public static let rowDisabledLabel = MsgrColor.muted
    public static let rowValue = MsgrColor.muted
    public static let rowSize = MsgrMetric.bodySize
    /// The Invite link and timer glyphs (stroked in the flat accent).
    public static let rowIcon = MsgrColor.accent

    /// A row title's colour: muted while the row is disabled.
    public static func rowLabelColor(isDisabled: Bool) -> Color {
        isDisabled ? rowDisabledLabel : rowLabel
    }

    // MARK: Members

    public static let memberRowHeight = MsgrMetric.groupMemberRowHeight
    public static let memberAvatarSize = MsgrMetric.groupMemberAvatarSize
    public static let memberAvatarCornerRadius = MsgrMetric.groupMemberAvatarCornerRadius
    public static let memberAvatarTextSize = MsgrMetric.conversationAvatarTextSize
    public static let memberLineGap = MsgrMetric.groupMemberLineGap
    public static let memberName = MsgrColor.text
    public static let memberRole = MsgrColor.muted
    public static let memberRoleSize = MsgrMetric.captionSize
    /// The Admin badge: a 1 px flat-accent outline and accent text (an outline, so never the fade).
    public static let badge = MsgrColor.accent
    public static let badgeHeight = MsgrMetric.groupBadgeHeight
    public static let badgePadding = MsgrMetric.groupBadgePadding
    public static let badgeCornerRadius = MsgrMetric.groupBadgeCornerRadius
    public static let badgeBorder = MsgrMetric.hairline
    public static let badgeSize = MsgrMetric.captionSize
    /// Approve (accent) and Reject (muted) in the Requests section.
    public static let approve = MsgrColor.accent
    public static let reject = MsgrColor.muted

    // MARK: Leave group

    /// A soft destructive button: the flat `warn` on `warnSoft` (MSGR-27.8-IOS; DesignSystem.dc.html's `--warn-soft`
    /// role, formerly `#3A1F18`).
    public static let leaveFill = MsgrColor.warnSoft
    public static let leaveForeground = MsgrColor.warn
    public static let leaveHeight = MsgrMetric.groupLeaveHeight
    public static let leaveBottomPadding = MsgrMetric.groupLeaveBottomPadding
    public static let failure = MsgrColor.warn

    // MARK: Type

    /// The group avatar's initials (Bricolage 700, 24 pt).
    static var avatarFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: avatarTextSize)
    }

    /// The group name (Bricolage 700, 26 pt).
    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: nameSize)
    }

    /// Body copy: the member line, row labels and values (Hanken 400, 15 pt).
    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: rowSize)
    }

    /// Edit, a member's name and Leave group (Hanken 600, 15 pt).
    static var strongFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: rowSize)
    }

    /// An action tile's label, a role line and the Admin badge (Hanken 400, 13 pt).
    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: actionLabelSize)
    }

    /// A section header (Hanken 600, 13 pt, uppercase).
    static var sectionFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: sectionHeaderSize)
    }

    /// A member tile's initials (Hanken 600, 14 pt).
    static var memberAvatarFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: memberAvatarTextSize)
    }
}
