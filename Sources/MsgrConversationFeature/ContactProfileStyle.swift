import MsgrDesign
import SwiftUI

/// Every visual value the contact profile draws with (MSGR-18.2-IOS, the Contact info artboard), mapped to MsgrDesign
/// tokens only — no literal color or size is spelled here, so a design-system swap is a change to this file or to
/// Tokens.swift / ContactProfileMetrics.swift. `ContactProfileStyleTests` pins the values.
public enum ContactProfileStyle {
    // MARK: Screen

    public static let screenBackground = MsgrColor.background
    public static let screenPadding = MsgrMetric.screenPadding
    public static let screenGap = MsgrMetric.contactProfileScreenGap
    public static let bottomPadding = MsgrMetric.groupLeaveBottomPadding
    /// Every row and button is at least this tall (and the back control this wide).
    public static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header (Back)

    public static let headerHeight = MsgrMetric.groupHeaderHeight
    public static let headerInset = MsgrMetric.navHeaderInset
    public static let headerForeground = MsgrColor.text
    public static let backIconSize = MsgrMetric.iconSize

    // MARK: Hero (avatar, name, verified seal)

    public static let avatarSize = MsgrMetric.contactProfileAvatarSize
    public static let avatarCornerRadius = MsgrMetric.contactProfileAvatarCornerRadius
    public static let avatarTextSize = MsgrMetric.contactProfileAvatarTextSize
    public static let heroGap = MsgrMetric.contactProfileHeroGap
    public static let name = MsgrColor.text
    public static let nameSize = MsgrMetric.navTitleSize
    public static let nameTracking = MsgrMetric.navTitleTracking
    public static let titleGap = MsgrMetric.conversationTitleGap

    /// The initials tile uses the conversation's `ConversationHeaderContent.tintIndex`, matching the header and
    /// Group info (MSGR-11.93-IOS). The shared lookup wraps indices, including negative ones; index 0 keeps the
    /// existing accent-dim fill (lime on moss).
    public static func initialsTint(index: Int) -> MsgrAvatarTint {
        ConversationStyle.tint(index: index)
    }

    // MARK: Action buttons (Message, Voice, Video)

    public static let actionHeight = MsgrMetric.groupActionHeight
    public static let actionGap = MsgrMetric.groupActionGap
    public static let actionInnerGap = MsgrMetric.groupActionInnerGap
    /// MSGR-27.12-IOS: the call shortcuts are tappable cards on the shared neutral fade; a disabled one (Voice / Video
    /// under a changed safety number) stays flat `surface`.
    public static let actionFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    public static let actionForeground = MsgrColor.text
    public static let actionDisabledForeground = MsgrColor.muted
    public static let actionLabelSize = MsgrMetric.captionSize
    public static let iconSize = MsgrMetric.groupIconSize

    // MARK: Cards and rows

    public static let cardFill = MsgrColor.surface
    public static let cardCornerRadius = MsgrMetric.groupCardCornerRadius
    /// The rule between card rows (the screen background, like Group info's).
    public static let rowDivider = MsgrColor.background
    public static let rowDividerHeight = MsgrMetric.hairline
    public static let rowPadding = MsgrMetric.groupRowPadding
    public static let rowGap = MsgrMetric.settingsRowGap
    public static let rowHeight = MsgrMetric.settingsRowHeight
    public static let rowLabel = MsgrColor.text
    /// A disabled row's title (Disappearing messages where the timer cannot change): the muted colour.
    public static let rowDisabledLabel = MsgrColor.muted
    public static let rowValue = MsgrColor.muted
    public static let rowSize = MsgrMetric.bodySize
    /// Verified reads in the accent colour; Not verified in the muted one.
    public static let verifiedValue = MsgrColor.accent
    public static let unverifiedValue = MsgrColor.muted
    /// The username's mono face size (`name.NN`).
    public static let usernameSize = MsgrMetric.settingsValueMonoSize
    public static let valueGap = MsgrMetric.settingsValueGap
    public static let chevron = MsgrColor.muted
    public static let chevronSize = MsgrMetric.settingsChevronSize
    public static let failure = MsgrColor.warn

    // MARK: Block

    /// The full-width destructive button (Group info's Leave group fill and text).
    public static let blockFill = MsgrColor.warnSoft
    public static let blockForeground = MsgrColor.warn
    public static let blockHeight = MsgrMetric.groupLeaveHeight

    /// A row title's colour: muted while the row is disabled.
    public static func rowLabelColor(isDisabled: Bool) -> Color {
        isDisabled ? rowDisabledLabel : rowLabel
    }

    /// The Verify row's value colour for the stored verified state.
    public static func verifyValueColor(isVerified: Bool) -> Color {
        isVerified ? verifiedValue : unverifiedValue
    }

    // MARK: Type

    static var avatarFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: avatarTextSize)
    }

    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: nameSize)
    }

    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: rowSize)
    }

    static var strongFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: rowSize)
    }

    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: actionLabelSize)
    }

    /// The username value (JetBrains Mono 500).
    static var usernameFont: Font {
        MsgrFont.scaled(MsgrFont.monoMedium, size: usernameSize)
    }
}
