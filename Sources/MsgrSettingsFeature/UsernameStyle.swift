import MsgrDesign
import SwiftUI

/// Every visual value the Username screen draws with, by semantic role, each mapped to a MsgrDesign token
/// (design/msgr/Username.dc.html). Views read colors, faces and sizes ONLY through here, so a design-system swap is a
/// change to this one file (or to Tokens.swift). No literal color or size is spelled here.
///
/// Deliberate deviations, following the design of record over the ticket's prose:
/// - The QR tile is the artboard's `#EEF1EC` (`MsgrColor.text`) inside the accent card, with `onAccent` modules, not
///   "on MsgrColor.surface" as the ticket text says.
/// - The artboard draws no pending-reservation state; while `nickname.NN` waits for confirmation a Confirm username
///   button in the screen's primary style (accent fill, onAccent text, the footer buttons' 48 pt and radius) appears
///   beneath the explanation. It is the only element the artboard does not show.
/// - The Reset link and QR code button is disabled until MSGR-2.4-SERVER, so it carries a caption footnote beneath.
enum UsernameStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let screenGap = MsgrMetric.usernameScreenGap
    static let minHitTarget = MsgrMetric.minHitTarget
    static let hairline = MsgrMetric.hairline

    // MARK: Header (shared with Privacy)

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerInset = MsgrMetric.navHeaderInset
    static let headerGap = MsgrMetric.navHeaderGap
    static let headerForeground = MsgrColor.text
    static let backIconSize = MsgrMetric.iconSize
    static let titleFace = MsgrFont.displayBold
    static let titleSize = MsgrMetric.navTitleSize
    static let titleTracking = MsgrMetric.navTitleTracking

    // MARK: Copy

    static let bodyFace = MsgrFont.bodyRegular
    static let bodySize = MsgrMetric.bodySize
    static let introForeground = MsgrColor.muted
    static let captionSize = MsgrMetric.captionSize
    static let captionForeground = MsgrColor.muted
    static let errorForeground = MsgrColor.warn

    // MARK: Field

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
    static let fieldFace = MsgrFont.monoMedium
    static let fieldTextSize = MsgrMetric.usernameFieldTextSize
    static let fieldForeground = MsgrColor.text
    static let fieldPlaceholder = MsgrColor.muted
    static let suffixForeground = MsgrColor.accent

    // MARK: Card

    /// MSGR-27.7-IOS: the QR card is filled with the shared accent fade.
    static let cardBackground = MsgrColor.accentFade
    static let cardForeground = MsgrColor.onAccent
    static let cardCornerRadius = MsgrMetric.usernameCardCornerRadius
    static let cardPadding = MsgrMetric.usernameCardPadding
    static let cardGap = MsgrMetric.usernameCardGap
    static let qrSize = MsgrMetric.usernameQRSize
    static let qrCornerRadius = MsgrMetric.usernameQRCornerRadius
    static let qrInset = MsgrMetric.usernameQRInset
    static let qrTile = MsgrColor.text
    static let qrModules = MsgrColor.onAccent
    static let linkFace = MsgrFont.monoMedium
    static let linkSize = MsgrMetric.usernameLinkSize
    static let cardButtonGap = MsgrMetric.usernameCardButtonGap
    static let cardButtonCornerRadius = MsgrMetric.usernameCardButtonCornerRadius
    static let cardButtonFace = MsgrFont.bodySemiBold
    static let shareFill = MsgrColor.onAccent
    /// Share link's text on its `onAccent` (navy) fill: `accent1`, which reads on navy in both themes (MSGR-27.7-IOS;
    /// the light theme's deep `accent` would not).
    static let shareText = MsgrColor.accent1
    static let copyBorder = MsgrColor.onAccent
    static let copyText = MsgrColor.onAccent

    // MARK: Warning

    static let warningBackground = MsgrColor.warnTint
    static let warningForeground = MsgrColor.warn
    static let warningPadding = MsgrMetric.usernameWarningPadding
    static let warningGap = MsgrMetric.usernameWarningGap
    static let warningCornerRadius = MsgrMetric.usernameFieldCornerRadius
    static let warningIconSize = MsgrMetric.searchIconSize
    static let warningTextSize = MsgrMetric.usernameWarningTextSize

    // MARK: Footer and Confirm

    static let footerGap = MsgrMetric.usernameFooterGap
    static let footerButtonHeight = MsgrMetric.usernameFooterButtonHeight
    static let footerButtonCornerRadius = MsgrMetric.usernameFooterButtonCornerRadius
    static let footerButtonFace = MsgrFont.bodySemiBold
    /// MSGR-27.12-IOS: the secondary footer button on the shared neutral fade (flat `surface` while disabled).
    static let resetFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let resetText = MsgrColor.text
    static let deleteText = MsgrColor.warn
    /// MSGR-27.7-IOS: Confirm username is filled with the shared accent fade.
    static let confirmFill = MsgrColor.accentFade
    static let confirmText = MsgrColor.onAccent
    static let disabledFill = MsgrColor.surface2
    static let disabledText = MsgrColor.muted

    /// Confirm username's fill while a request is (or is not) in flight.
    static func confirmBackground(isWorking: Bool) -> AnyShapeStyle {
        isWorking ? AnyShapeStyle(disabledFill) : AnyShapeStyle(confirmFill)
    }

    /// A face from this style at its design size, Dynamic Type scaled.
    static func font(_ face: String, _ size: CGFloat) -> Font {
        MsgrFont.scaled(face, size: size)
    }
}
