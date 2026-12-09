import MsgrDesign
import SwiftUI

/// Every visual value of the iPad link screen (MSGR-32.2-IOS, design/msgr/DesktopLink.dc.html), mapped only to
/// MsgrDesign tokens — the ONE place to swap them for design-system tokens.
///
/// The artboard's geometry is `MsgrMetric.deviceLink*` verbatim. Its colours are the RETIRED lime accent (the
/// card fill and the dark ink, both refused by TokensSweepTests since MSGR-27.7-IOS), so each maps to its current
/// role: the QR card fills with the shared `accentFade` under `onAccent` ink (like the Username QR card), the step
/// badges are `accentSoft` with `accent` digits, the body and note text `muted`, the note's outline `border`, and the
/// QR plate is the appearance-independent `deviceLinkQRPlate` (white) under `deviceLinkQRModules` (near-black).
enum DeviceLinkStyle {
    // MARK: Page

    static let background = MsgrColor.background
    static let pagePadding = EdgeInsets(
        top: MsgrMetric.deviceLinkPageVertical,
        leading: MsgrMetric.deviceLinkPageHorizontal,
        bottom: MsgrMetric.deviceLinkPageVertical,
        trailing: MsgrMetric.deviceLinkPageHorizontal
    )
    static let maxWidth = MsgrMetric.deviceLinkMaxWidth
    static let columnGap = MsgrMetric.deviceLinkColumnGap
    static let textGap = MsgrMetric.deviceLinkTextGap
    static let textMaxWidth = MsgrMetric.deviceLinkTextMaxWidth

    // MARK: Text column

    static let bodyFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.rowNameSize)
    static let bodyInk = MsgrColor.muted
    static let stepFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.rowNameSize)
    static let stepInk = MsgrColor.text
    static let stepGap = MsgrMetric.deviceLinkStepGap
    static let stepBadgeSize = MsgrMetric.deviceLinkStepBadgeSize
    static let stepBadgeShape = RoundedRectangle(cornerRadius: MsgrMetric.deviceLinkStepBadgeRadius, style: .continuous)
    static let stepBadgeFill = MsgrColor.accentSoft
    static let stepBadgeInk = MsgrColor.accent
    static let stepBadgeFont = MsgrFont.scaled(MsgrFont.monoMedium, size: MsgrMetric.rowNameSize)

    static let noteShape = RoundedRectangle(cornerRadius: MsgrMetric.deviceLinkNoteRadius, style: .continuous)
    static let notePadding = EdgeInsets(
        top: MsgrMetric.deviceLinkNotePaddingVertical,
        leading: MsgrMetric.deviceLinkNotePaddingHorizontal,
        bottom: MsgrMetric.deviceLinkNotePaddingVertical,
        trailing: MsgrMetric.deviceLinkNotePaddingHorizontal
    )
    static let noteSpacing = MsgrMetric.deviceLinkNoteSpacing
    static let noteIconSize = MsgrMetric.deviceLinkNoteIconSize
    static let noteIconInk = MsgrColor.accent
    static let noteIcon = "lock"
    static let noteFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.deviceLinkNoteTextSize)
    static let noteInk = MsgrColor.muted
    static let noteBorder = MsgrColor.border
    static let noteBorderWidth = MsgrMetric.deviceLinkNoteBorderWidth

    // MARK: QR card

    static let cardFill = MsgrColor.accentFade
    static let cardInk = MsgrColor.onAccent
    static let cardShape = RoundedRectangle(cornerRadius: MsgrMetric.deviceLinkCardRadius, style: .continuous)
    static let cardPadding = MsgrMetric.deviceLinkCardPadding
    static let cardGap = MsgrMetric.deviceLinkCardGap
    static let qrMaxSize = MsgrMetric.deviceLinkQRMaxSize
    static let qrShape = RoundedRectangle(cornerRadius: MsgrMetric.deviceLinkQRRadius, style: .continuous)
    static let qrInset = MsgrMetric.deviceLinkQRInset
    /// Dark modules on a light plate in both appearances: the Android producer's ZXing scanner cannot decode an
    /// inverted symbol, and the QR is the only way to link an iPad.
    static let qrTile = MsgrColor.deviceLinkQRPlate
    static let qrModules = MsgrColor.deviceLinkQRModules
    static let statusFont = MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.rowNameSize)

    static let buttonHeight = MsgrMetric.deviceLinkButtonHeight
    static let buttonShape = RoundedRectangle(cornerRadius: MsgrMetric.deviceLinkButtonRadius, style: .continuous)
    static let buttonPadding = MsgrMetric.deviceLinkButtonPadding
    static let buttonBorderWidth = MsgrMetric.deviceLinkButtonBorderWidth
    static let buttonFont = MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.rowNameSize)
}
