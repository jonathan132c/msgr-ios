import MsgrDesign
import SwiftUI

/// Every visual value the registration Restore from backup step draws with, by semantic role, each mapped to a
/// MsgrDesign token. The design of record (design/msgr/Backups.dc.html) draws the backup setup's key screen; restore
/// reuses its roles one for one — the 52 pt header (eyebrow over the 24 pt Bricolage title), the muted body copy, the
/// surface key card (uppercase label, 4 × 4 JetBrains Mono grid, 10 pt rows / 8 pt columns) and the 52 pt accent
/// primary button over its footnote — rather than inventing a layout. No literal color or size is spelled here.
enum RegistrationRestoreStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let screenGap = MsgrMetric.backupScreenGap
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerForeground = MsgrColor.text
    static let eyebrowFace = MsgrFont.bodyRegular
    static let eyebrowSize = MsgrMetric.captionSize
    static let eyebrowForeground = MsgrColor.muted
    static let titleFace = MsgrFont.displayBold
    static let titleSize = MsgrMetric.backupTitleSize
    static let titleTracking = MsgrMetric.navTitleTracking

    // MARK: Copy

    static let bodyFace = MsgrFont.bodyRegular
    static let bodySize = MsgrMetric.bodySize
    static let bodyForeground = MsgrColor.muted
    static let failureFace = MsgrFont.bodyMedium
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
    /// The artboard's 4 × 4 grid, drawn at every standard Dynamic Type size.
    static let gridColumns = 4
    /// MSGR-11.179-IOS: the grid at accessibility sizes, where four columns leave a group's four characters no room.
    static let accessibilityGridColumns = 2
    static let gridRowGap = MsgrMetric.backupKeyRowGap
    static let gridColumnGap = MsgrMetric.backupKeyColumnGap
    static let groupFace = MsgrFont.monoMedium
    static let groupSize = MsgrMetric.backupKeyGroupSize
    /// MSGR-11.179-IOS: the cap on a group's Dynamic Type growth, so its four characters fit their column.
    static let groupMaxSize = MsgrMetric.backupKeyGroupMaxSize
    static let groupTracking = MsgrMetric.backupKeyGroupTracking
    static let groupForeground = MsgrColor.text
    /// A group field is never below the 44 pt hit target.
    static let groupHeight = max(MsgrMetric.usernameFieldHeight, MsgrMetric.minHitTarget)
    static let groupCornerRadius = MsgrMetric.usernameFieldCornerRadius
    static let groupFill = MsgrColor.surface2
    static let groupBorder = MsgrColor.border
    static let groupFocusedBorder = MsgrColor.accent
    static let hairline = MsgrMetric.hairline

    // MARK: Actions

    static let primaryHeight = max(MsgrMetric.backupPrimaryHeight, MsgrMetric.minHitTarget)
    static let primaryCornerRadius = MsgrMetric.backupPrimaryCornerRadius
    static let primaryFace = MsgrFont.bodySemiBold
    static let primarySize = MsgrMetric.backupPrimaryTextSize
    static let secondaryFace = MsgrFont.bodyMedium
    static let secondaryForeground = MsgrColor.accent
    static let footerGap = MsgrMetric.backupFooterGap
    static let footnoteSize = MsgrMetric.captionSize
    static let footnoteForeground = MsgrColor.muted
    static let progressTint = MsgrColor.accent

    /// MSGR-27.7-IOS: the enabled primary button is filled with the shared accent fade.
    static let primaryEnabledFill = MsgrColor.accentFade
    static let primaryDisabledFill = MsgrColor.surface2

    /// MSGR-11.198-IOS: the comparable `MsgrAccentFill` (Tokens+Accent.swift), so a style test asserts each branch.
    static func primaryFill(enabled: Bool) -> MsgrAccentFill {
        enabled ? .fade(primaryEnabledFill) : .flat(primaryDisabledFill)
    }

    static func primaryForeground(enabled: Bool) -> Color {
        enabled ? MsgrColor.onAccent : MsgrColor.muted
    }

    /// The key grid's column count for the reader's Dynamic Type size: 4 at the standard sizes, 2 at accessibility
    /// sizes.
    static func gridColumns(for size: DynamicTypeSize) -> Int {
        size.isAccessibilitySize ? accessibilityGridColumns : gridColumns
    }

    /// A face from this style at its design size, Dynamic Type scaled.
    static func font(_ face: String, _ size: CGFloat) -> Font {
        MsgrFont.scaled(face, size: size)
    }

    /// A key group's mono face, Dynamic Type scaled but never above `groupMaxSize`.
    static func groupFont() -> Font {
        MsgrFont.scaled(groupFace, size: groupSize, maximumSize: groupMaxSize)
    }
}
