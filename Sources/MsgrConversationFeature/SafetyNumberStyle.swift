import MsgrDesign
import SwiftUI

/// Every visual value the Verify safety number screen and the blocked-send banner draw with (MSGR-2.7-IOS), mapped to
/// MsgrDesign tokens only. The digits are JetBrains Mono 500 (`MsgrFont.monoMedium`); the verified badge is the same
/// accent check the conversation header and the chat list draw. No literal color or size is spelled here.
enum SafetyNumberStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let sectionGap = MsgrMetric.safetyNumberSectionGap
    static let minHitTarget = MsgrMetric.minHitTarget
    static let iconSize = MsgrMetric.iconSize

    // MARK: Header

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerInset = MsgrMetric.navHeaderInset
    static let headerGap = MsgrMetric.navHeaderGap
    static let headerForeground = MsgrColor.text
    static let titleSize = MsgrMetric.navTitleSize

    // MARK: Digits and QR

    static let tileFill = MsgrColor.surface
    static let tileCornerRadius = MsgrMetric.safetyNumberTileCornerRadius
    static let tilePadding = MsgrMetric.safetyNumberTilePadding
    static let digits = MsgrColor.text
    static let digitSize = MsgrMetric.safetyNumberDigitSize
    static let groupGap = MsgrMetric.safetyNumberGroupGap
    static let lineGap = MsgrMetric.safetyNumberLineGap
    static let qrSize = MsgrMetric.safetyNumberQRSize
    /// The quiet zone around the QR code: the light `text` tone, so the black-on-white code reads as dark-on-light
    /// on the dark screen, as scanners expect.
    static let qrBackground = MsgrColor.text
    static let explanation = MsgrColor.muted
    static let explanationSize = MsgrMetric.captionSize

    // MARK: Actions and banners

    /// MSGR-27.7-IOS: the accent actions and the match banner are filled with the shared accent fade.
    static let actionFill = MsgrColor.accentFade
    static let actionForeground = MsgrColor.onAccent
    static let actionCornerRadius = MsgrMetric.composerCornerRadius
    /// MSGR-27.7-IOS: Mark as verified is the shared accent-fade switch, never a flat-tinted system Toggle.
    static let toggleStyle = MsgrAccentSwitchStyle()
    /// The loading indicator's flat accent tint.
    static let progressTint = MsgrColor.accent
    static let labelForeground = MsgrColor.text
    static let labelSize = MsgrMetric.bodySize
    static let bannerCornerRadius = MsgrMetric.safetyNumberBannerCornerRadius
    static let bannerPadding = MsgrMetric.safetyNumberBannerPadding
    static let matchFill = MsgrColor.accentFade
    static let matchForeground = MsgrColor.onAccent
    static let mismatchFill = MsgrColor.surface2
    static let mismatchForeground = MsgrColor.warn
    static let verified = MsgrColor.accent
    static let verifiedIconSize = MsgrMetric.verifiedIconSize

    // MARK: Scanner

    static let viewfinderSize = MsgrMetric.scannerViewfinderSize
    static let viewfinderBorder = MsgrColor.accent
    static let viewfinderLineWidth = MsgrMetric.hairline * 2

    // MARK: Type

    /// The digit groups (JetBrains Mono 500, 20 pt).
    static var digitFont: Font {
        MsgrFont.scaled(MsgrFont.monoMedium, size: digitSize)
    }

    /// The screen title (Bricolage 700, 26 pt).
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: titleSize)
    }

    /// Labels and buttons (Hanken 600, 15 pt).
    static var labelFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: labelSize)
    }

    /// The explanation and banners (Hanken 400, 13 pt).
    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: explanationSize)
    }
}
