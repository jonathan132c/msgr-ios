import MsgrDesign
import SwiftUI

/// Every visual value secure-backup setup draws with, by semantic role, each mapped to a MsgrDesign token
/// (design/msgr/Backups.dc.html). Views read colors, faces and sizes ONLY through here, so a design-system swap is a
/// change to this one file (or to Tokens.swift). No literal color or size is spelled here.
///
/// The artboard draws step 2 only; steps 1 and 3 and the done state reuse its header, body copy, card, field and
/// primary-button roles rather than inventing new ones.
enum BackupSetupStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let screenGap = MsgrMetric.backupScreenGap
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerInset = MsgrMetric.navHeaderInset
    static let headerGap = MsgrMetric.navHeaderGap
    static let headerForeground = MsgrColor.text
    static let backIconSize = MsgrMetric.iconSize
    static let stepFace = MsgrFont.bodyRegular
    static let stepSize = MsgrMetric.captionSize
    static let stepForeground = MsgrColor.muted
    static let titleFace = MsgrFont.displayBold
    static let titleSize = MsgrMetric.backupTitleSize
    static let titleTracking = MsgrMetric.navTitleTracking

    // MARK: Copy

    static let bodyFace = MsgrFont.bodyRegular
    static let bodySize = MsgrMetric.bodySize
    static let bodyForeground = MsgrColor.muted
    static let strongForeground = MsgrColor.text
    static let failureForeground = MsgrColor.warn

    // MARK: Key card

    static let cardBackground = MsgrColor.surface
    static let cardPadding = MsgrMetric.backupKeyCardPadding
    static let cardCornerRadius = MsgrMetric.backupKeyCardCornerRadius
    static let cardGap = MsgrMetric.backupKeyCardGap
    static let labelFace = MsgrFont.bodySemiBold
    static let labelSize = MsgrMetric.settingsSectionHeaderSize
    static let labelTracking = MsgrMetric.settingsSectionHeaderTracking
    static let labelForeground = MsgrColor.muted
    static let copyIconSize = MsgrMetric.searchIconSize
    static let copyForeground = MsgrColor.accent
    static let gridColumns = 4
    static let gridRowGap = MsgrMetric.backupKeyRowGap
    static let gridColumnGap = MsgrMetric.backupKeyColumnGap
    static let groupFace = MsgrFont.monoMedium
    static let groupSize = MsgrMetric.backupKeyGroupSize
    static let groupTracking = MsgrMetric.backupKeyGroupTracking

    /// A group's color: the artboard's checkerboard of `text` and `accent` (`BackupSetupPresenter.isAccentGroup`).
    static func groupForeground(isAccent: Bool) -> Color {
        isAccent ? MsgrColor.accent : MsgrColor.text
    }

    // MARK: Key actions

    static let actionGap = MsgrMetric.backupKeyColumnGap
    static let actionHeight = MsgrMetric.backupActionHeight
    static let actionCornerRadius = MsgrMetric.backupActionCornerRadius
    /// MSGR-27.12-IOS: the key actions are secondary buttons on the shared neutral fade (flat `surface2` disabled).
    static let actionFill = MsgrNeutralFill(disabled: MsgrColor.surface2)
    static let actionForeground = MsgrColor.text
    static let actionFace = MsgrFont.bodySemiBold

    // MARK: Tier cards

    static let tierGap = MsgrMetric.backupKeyColumnGap
    static let tierPadding = MsgrMetric.backupTierPadding
    static let tierCornerRadius = MsgrMetric.backupTierCornerRadius
    static let tierBorderWidth = MsgrMetric.backupTierBorder
    static let tierLineGap = MsgrMetric.backupTierGap
    static let tierForeground = MsgrColor.text
    static let tierEyebrowFace = MsgrFont.bodySemiBold
    static let tierEyebrowSize = MsgrMetric.captionSize
    static let tierTitleFace = MsgrFont.displayBold
    static let tierTitleSize = MsgrMetric.backupTierTitleSize
    static let tierDetailFace = MsgrFont.bodyRegular
    static let tierDetailSize = MsgrMetric.captionSize
    static let tierDetailForeground = MsgrColor.muted

    static func tierFill(selected: Bool) -> Color? {
        selected ? MsgrColor.timerSelectedFill : nil
    }

    static func tierBorder(selected: Bool) -> Color {
        selected ? MsgrColor.accent : MsgrColor.border
    }

    static func tierEyebrowForeground(selected: Bool) -> Color {
        selected ? MsgrColor.accent : MsgrColor.muted
    }

    // MARK: Acknowledgment

    static let ackBackground = MsgrColor.warnTint
    static let ackForeground = MsgrColor.warn
    static let ackPadding = MsgrMetric.backupAckPadding
    static let ackCornerRadius = MsgrMetric.backupAckCornerRadius
    static let ackGap = MsgrMetric.backupAckGap
    static let ackFace = MsgrFont.bodyRegular
    static let ackSize = MsgrMetric.backupAckTextSize
    static let checkboxSize = MsgrMetric.backupCheckboxSize

    // MARK: Confirmation fields (step 3, the Username field's roles)

    static let fieldHeight = MsgrMetric.usernameFieldHeight
    static let fieldCornerRadius = MsgrMetric.usernameFieldCornerRadius
    static let fieldPadding = MsgrMetric.usernameFieldPadding
    static let fieldBackground = MsgrColor.surface
    static let fieldBorder = MsgrColor.border
    static let fieldFace = MsgrFont.monoMedium
    static let fieldTextSize = MsgrMetric.backupKeyGroupSize
    static let fieldForeground = MsgrColor.text
    static let hairline = MsgrMetric.hairline

    // MARK: Back up now (MSGR-9.4-IOS: the key card's surface and label roles, the primary button's)

    static let lastBackupGap = MsgrMetric.backupKeyCardGap
    static let lastBackupValueFace = MsgrFont.bodySemiBold
    static let lastBackupValueSize = MsgrMetric.bodySize
    static let lastBackupValueForeground = MsgrColor.text
    /// Back up now is the primary button, never below the 44 pt hit target.
    static let backUpNowHeight = max(MsgrMetric.backupPrimaryHeight, MsgrMetric.minHitTarget)

    // MARK: Turn off (MSGR-9.7-IOS: the key-action button's roles, in the warn color)

    static let turnOffFill = actionFill
    static let turnOffForeground = MsgrColor.warn
    static let turnOffFace = MsgrFont.bodySemiBold
    /// Turn off is a key-action-sized button, never below the 44 pt hit target.
    static let turnOffHeight = max(MsgrMetric.backupActionHeight, MsgrMetric.minHitTarget)

    // MARK: Primary button and footnote

    static let primaryHeight = MsgrMetric.backupPrimaryHeight
    static let primaryCornerRadius = MsgrMetric.backupPrimaryCornerRadius
    static let primaryFace = MsgrFont.bodySemiBold
    static let primarySize = MsgrMetric.backupPrimaryTextSize
    static let footerGap = MsgrMetric.backupFooterGap
    static let footnoteSize = MsgrMetric.captionSize
    static let footnoteForeground = MsgrColor.muted

    /// MSGR-27.7-IOS: the enabled primary button is filled with the shared accent fade.
    static let primaryEnabledFill = MsgrColor.accentFade
    static let primaryDisabledFill = MsgrColor.surface2

    static func primaryFill(enabled: Bool) -> MsgrAccentFill {
        enabled ? .fade(primaryEnabledFill) : .flat(primaryDisabledFill)
    }

    static func primaryForeground(enabled: Bool) -> Color {
        enabled ? MsgrColor.onAccent : MsgrColor.muted
    }

    /// A face from this style at its design size, Dynamic Type scaled.
    static func font(_ face: String, _ size: CGFloat) -> Font {
        MsgrFont.scaled(face, size: size)
    }
}
