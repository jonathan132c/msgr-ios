import MsgrDesign
import SwiftUI

/// Every visual value the onboarding flow (MSGR-4.19-IOS) draws with, by semantic role, each mapped to a MsgrDesign
/// token. The views read colors, faces and sizes ONLY through here, so a design-system swap is a change to this one
/// file (or to Tokens.swift). No literal color or size is spelled here.
///
/// The username step reuses the Username screen's field treatment (design/msgr/Username.dc.html: the accent-bordered
/// mono field with the accent `.NN` suffix); the primary and Skip buttons reuse its 48 pt footer button metrics. The
/// header follows the board's exports design/msgr/OnboardUsername / OnboardProfile / OnboardContacts.dc.html: a 44 pt
/// back chevron on steps 2 and 3, the accent mono "Step n of 3" eyebrow and the display-bold title. The exports' 3-part
/// progress bar is not drawn (MsgrDesign has no segment token yet; the eyebrow carries the same information). Any value
/// the design specifies differently is changed here, and only here.
enum OnboardingStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let screenGap = MsgrMetric.usernameScreenGap
    static let minHitTarget = MsgrMetric.minHitTarget
    static let hairline = MsgrMetric.hairline

    // MARK: Header

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerForeground = MsgrColor.text
    static let titleFace = MsgrFont.displayBold
    static let titleSize = MsgrMetric.navTitleSize
    static let titleTracking = MsgrMetric.navTitleTracking
    /// The "Step n of 3" label: the design's accent mono eyebrow.
    static let progressFace = MsgrFont.monoMedium
    static let progressSize = MsgrMetric.settingsSectionHeaderSize
    static let progressTracking = MsgrMetric.settingsSectionHeaderTracking
    static let progressForeground = MsgrColor.accent
    /// The Back chevron above the header on profile setup and find contacts (a 44 pt target).
    static let backIconSize = MsgrMetric.iconSize
    static let backForeground = MsgrColor.text

    // MARK: Copy

    static let bodyFace = MsgrFont.bodyRegular
    static let bodySize = MsgrMetric.bodySize
    static let introForeground = MsgrColor.muted
    static let captionSize = MsgrMetric.captionSize
    static let captionForeground = MsgrColor.muted
    static let errorForeground = MsgrColor.warn
    static let availableForeground = MsgrColor.accent

    // MARK: Fields

    static let labelFace = MsgrFont.bodySemiBold
    static let labelSize = MsgrMetric.settingsSectionHeaderSize
    static let labelTracking = MsgrMetric.settingsSectionHeaderTracking
    static let labelForeground = MsgrColor.muted
    static let fieldLabelGap = MsgrMetric.usernameFieldLabelGap
    static let fieldHeight = MsgrMetric.usernameFieldHeight
    static let fieldCornerRadius = MsgrMetric.usernameFieldCornerRadius
    static let fieldPadding = MsgrMetric.usernameFieldPadding
    static let fieldBackground = MsgrColor.surface
    static let fieldBorder = MsgrColor.accent
    static let usernameFace = MsgrFont.monoMedium
    static let usernameTextSize = MsgrMetric.usernameFieldTextSize
    static let textFace = MsgrFont.bodyRegular
    static let fieldForeground = MsgrColor.text
    static let fieldPlaceholder = MsgrColor.muted
    static let suffixForeground = MsgrColor.accent

    // MARK: Buttons

    static let buttonGap = MsgrMetric.usernameFooterGap
    static let buttonHeight = MsgrMetric.usernameFooterButtonHeight
    static let buttonCornerRadius = MsgrMetric.usernameFooterButtonCornerRadius
    static let buttonFace = MsgrFont.bodySemiBold
    /// MSGR-27.7-IOS: the enabled Next / Done button is filled with the shared accent fade.
    static let primaryFill = MsgrColor.accentFade
    static let primaryText = MsgrColor.onAccent
    static let disabledFill = MsgrColor.surface2
    static let disabledText = MsgrColor.muted
    static let skipText = MsgrColor.text

    /// The primary button's fill for its enabled state.
    static func primaryBackground(isEnabled: Bool) -> AnyShapeStyle {
        isEnabled ? AnyShapeStyle(primaryFill) : AnyShapeStyle(disabledFill)
    }

    /// A face from this style at its design size, Dynamic Type scaled.
    static func font(_ face: String, _ size: CGFloat) -> Font {
        MsgrFont.scaled(face, size: size)
    }
}
