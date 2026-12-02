import MsgrCore
import MsgrDesign
import SwiftUI

/// Every visual value the Add members screen draws with (design/msgr/AddMembers.dc.html, MSGR-6.5-IOS), mapped to
/// MsgrDesign tokens only — no literal color or size is spelled here, so a design-system swap is a change to this file
/// or to Tokens.swift / AddMembersMetrics.swift. `AddMembersStyleTests` pins the values the artboard draws.
public enum AddMembersStyle {
    // MARK: Screen

    /// `background: #0F1315`.
    public static let screenBackground = MsgrColor.background
    public static let screenPadding = MsgrMetric.screenPadding
    public static let minHitTarget = MsgrMetric.minHitTarget
    /// `color: #EEF1EC`.
    public static let text = MsgrColor.text
    /// `color: #9BA7A6`: the subtitle, row lines, footnotes.
    public static let muted = MsgrColor.muted

    // MARK: Header

    public static let headerHeight = MsgrMetric.navHeaderHeight
    public static let headerInset = MsgrMetric.navHeaderInset
    public static let headerGap = MsgrMetric.addMembersHeaderGap
    public static let backIconSize = MsgrMetric.iconSize
    public static let titleSize = MsgrMetric.addMembersTitleSize
    public static let titleTracking = MsgrMetric.navTitleTracking
    public static let captionSize = MsgrMetric.captionSize

    // MARK: Search

    public static let searchTopPadding = MsgrMetric.addMembersSearchTopPadding
    public static let searchHeight = MsgrMetric.searchFieldHeight
    public static let searchCornerRadius = MsgrMetric.addMembersSearchCornerRadius
    public static let searchPadding = MsgrMetric.searchHorizontalPadding
    public static let searchIconGap = MsgrMetric.searchIconSpacing
    public static let searchIconSize = MsgrMetric.searchIconSize
    /// `background: #171C1F`.
    public static let searchFill = MsgrColor.surface

    // MARK: Chips

    public static let chipRowTopPadding = MsgrMetric.addMembersChipRowTopPadding
    public static let chipGap = MsgrMetric.chipSpacing
    /// The drawn capsule (`height: 36px`); the button's hit area is `minHitTarget`.
    public static let chipHeight = MsgrMetric.chipHeight
    public static let chipCornerRadius = MsgrMetric.chipCornerRadius
    public static let chipLeadingPadding = MsgrMetric.addMembersChipLeadingPadding
    public static let chipTrailingPadding = MsgrMetric.addMembersChipTrailingPadding
    /// The palette's selected-row fill (`timerSelectedFill`, `accentSoft` since MSGR-27.7-IOS).
    public static let chipFill = MsgrColor.timerSelectedFill
    public static let chipAvatarSize = MsgrMetric.addMembersChipAvatarSize
    public static let chipAvatarCornerRadius = MsgrMetric.addMembersChipAvatarCornerRadius
    public static let chipAvatarTextSize = MsgrMetric.addMembersChipAvatarTextSize
    public static let chipTextSize = MsgrMetric.addMembersChipTextSize
    public static let chipCloseSize = MsgrMetric.addMembersChipCloseSize

    // MARK: Tabs

    public static let tabsTopMargin = MsgrMetric.addMembersTabsTopMargin
    public static let tabsBottomMargin = MsgrMetric.addMembersTabsBottomMargin
    public static let tabsPadding = MsgrMetric.addMembersTabsPadding
    public static let tabsCornerRadius = MsgrMetric.addMembersTabsCornerRadius
    public static let tabCornerRadius = MsgrMetric.addMembersTabCornerRadius
    public static let tabGap = MsgrMetric.addMembersTabGap
    /// Each tab is at least `minHitTarget` tall (the artboard's 40 px + the control's padding).
    public static let tabHeight = MsgrMetric.minHitTarget
    /// `background: #171C1F`.
    public static let tabsFill = MsgrColor.surface
    /// The selected tab: `background: #1F262A`, `color: #EEF1EC`.
    public static let tabSelectedFill = MsgrColor.surface2
    public static let tabSelectedText = MsgrColor.text
    /// An unselected tab: `transparent`, `color: #9BA7A6`.
    public static let tabFill = MsgrColor.transparent
    public static let tabText = MsgrColor.muted

    // MARK: Rows

    public static let rowHeight = MsgrMetric.addMembersRowHeight
    public static let rowGap = MsgrMetric.rowSpacing
    public static let rowLineGap = MsgrMetric.addMembersRowLineGap
    public static let avatarSize = MsgrMetric.addMembersAvatarSize
    public static let avatarCornerRadius = MsgrMetric.addMembersAvatarCornerRadius
    public static let checkboxSize = MsgrMetric.addMembersCheckboxSize
    public static let checkboxCornerRadius = MsgrMetric.addMembersCheckboxCornerRadius
    public static let checkboxBorder = MsgrMetric.addMembersCheckboxBorder
    public static let checkSize = MsgrMetric.addMembersCheckSize
    /// A checked box: filled with the accent fade (MSGR-27.7-IOS), the tick `onAccent`.
    public static let checkedFill = MsgrColor.accentFade
    public static let checkMark = MsgrColor.onAccent
    /// An empty box: `2px solid #4A565B`.
    public static let uncheckedRing = MsgrColor.timerInactiveRing
    public static let memberOpacity = MsgrMetric.addMembersMemberOpacity
    public static let emptyMargin = MsgrMetric.addMembersEmptyMargin
    public static let footnoteTopMargin = MsgrMetric.addMembersFootnoteTopMargin
    public static let footnoteBottomMargin = MsgrMetric.addMembersFootnoteBottomMargin

    /// A person's tile tint: a stable hash of their handle, like Group info's member tiles.
    public static func tint(id: String) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[AvatarMonogram.tintIndex(for: id, count: tints.count)]
    }

    // MARK: Footer and buttons

    public static let footerTopPadding = MsgrMetric.addMembersFooterTopPadding
    public static let footerBottomPadding = MsgrMetric.addMembersFooterBottomPadding
    public static let footerGap = MsgrMetric.addMembersFooterGap
    /// `border-top: 1px solid #1F262A`.
    public static let footerDivider = MsgrColor.surface2
    public static let dividerHeight = MsgrMetric.hairline
    public static let buttonHeight = MsgrMetric.addMembersButtonHeight
    public static let secondaryButtonHeight = MsgrMetric.addMembersSecondaryButtonHeight
    public static let buttonCornerRadius = MsgrMetric.addMembersButtonCornerRadius
    public static let buttonTextSize = MsgrMetric.addMembersButtonTextSize
    /// The enabled primary button: the accent fade (MSGR-27.7-IOS) with `onAccent` text.
    public static let primaryFill = MsgrColor.accentFade
    public static let primaryText = MsgrColor.onAccent
    /// Cancel and the other secondary buttons: the shared neutral fade (MSGR-27.12-IOS, DesignSystem.dc.html),
    /// `#EEF1EC` text. The disabled Add button stays the flat `background: #1F262A` (`surface2`), `color: #9BA7A6`.
    public static let secondaryFill = MsgrNeutralFill(disabled: MsgrColor.surface2)
    public static let failure = MsgrColor.warn

    // MARK: Confirmation sheet and done state

    /// `rgba(5,7,8,0.7)`.
    public static let scrim = MsgrColor.scrim
    /// `background: #171C1F`.
    public static let sheetFill = MsgrColor.surface
    public static let sheetTopPadding = MsgrMetric.addMembersSheetTopPadding
    public static let sheetBottomPadding = MsgrMetric.addMembersSheetBottomPadding
    public static let sheetCornerRadius = MsgrMetric.addMembersSheetCornerRadius
    public static let sheetGap = MsgrMetric.addMembersSheetGap
    public static let sheetTitleSize = MsgrMetric.addMembersSheetTitleSize
    public static let doneTopPadding = MsgrMetric.addMembersDoneTopPadding
    public static let doneGap = MsgrMetric.addMembersDoneGap
    public static let doneInnerGap = MsgrMetric.addMembersDoneInnerGap
    public static let doneIconSize = MsgrMetric.addMembersDoneIconSize
    public static let doneIconCornerRadius = MsgrMetric.addMembersDoneIconCornerRadius
    public static let doneCheckSize = MsgrMetric.addMembersDoneCheckSize
    public static let doneTitleSize = MsgrMetric.addMembersDoneTitleSize
    public static let doneTextMaxWidth = MsgrMetric.addMembersDoneTextMaxWidth
    /// The tick tile: the selected-row fill with an `accent` tick.
    public static let doneIconFill = MsgrColor.timerSelectedFill
    public static let doneIcon = MsgrColor.accent

    // MARK: Type

    /// The title (Bricolage 700, 24 pt).
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: titleSize)
    }

    /// The sheet's title (Bricolage 700, 22 pt).
    static var sheetTitleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: sheetTitleSize)
    }

    /// The done state's title (Bricolage 700, 26 pt).
    static var doneTitleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: doneTitleSize)
    }

    /// Body copy and the search text (Hanken 400, 15 pt).
    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    /// Names, tabs and buttons (Hanken 600, 15 pt).
    static var strongFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    /// The subtitle, row lines and footnotes (Hanken 400, 13 pt).
    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: captionSize)
    }

    /// The primary button (Hanken 600, 16 pt).
    static var buttonFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: buttonTextSize)
    }

    /// A chip's name (Hanken 400, 14 pt).
    static var chipFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: chipTextSize)
    }

    /// A chip tile's initials (Hanken 600, 12 pt).
    static var chipAvatarFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: chipAvatarTextSize)
    }
}
