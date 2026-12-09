import SwiftUI

/// The iPad link screen's geometry (MSGR-32.2-IOS, design/msgr/DesktopLink.dc.html, the "Link desktop to phone"
/// artboard — the canvas has no iPad link screen, so the ticket reuses it): every value below is that artboard's inline
/// style. Its colours are the retired lime accent, so the shell's `DeviceLinkStyle` maps them to the current tokens.
public extension MsgrMetric {
    /// The page padding (`padding: 48px 24px`) and the content's maximum width (`max-width: 980px`).
    static let deviceLinkPageVertical: CGFloat = 48
    static let deviceLinkPageHorizontal: CGFloat = 24
    static let deviceLinkMaxWidth: CGFloat = 980
    /// The gap between the two columns (`gap: 48px`) and within the text column (`gap: 24px`).
    static let deviceLinkColumnGap: CGFloat = 48
    static let deviceLinkTextGap: CGFloat = 24
    /// The body line's and the note's maximum width (`max-width: 30rem`).
    static let deviceLinkTextMaxWidth: CGFloat = 480
    /// The numbered steps: 14 pt apart, a 36 pt badge of radius 12, 14 pt before the step's text.
    static let deviceLinkStepGap: CGFloat = 14
    static let deviceLinkStepBadgeSize: CGFloat = 36
    static let deviceLinkStepBadgeRadius: CGFloat = 12
    /// The 5-device / 45-day note: radius 16, 14 / 16 padding, a 20 pt lock 12 pt before 14 pt text, 1 pt border.
    static let deviceLinkNoteRadius: CGFloat = 16
    static let deviceLinkNotePaddingVertical: CGFloat = 14
    static let deviceLinkNotePaddingHorizontal: CGFloat = 16
    static let deviceLinkNoteSpacing: CGFloat = 12
    static let deviceLinkNoteIconSize: CGFloat = 20
    static let deviceLinkNoteTextSize: CGFloat = 14
    static let deviceLinkNoteBorderWidth: CGFloat = 1
    /// The QR card: radius 32, padding 32, 16 pt between its parts.
    static let deviceLinkCardRadius: CGFloat = 32
    static let deviceLinkCardPadding: CGFloat = 32
    static let deviceLinkCardGap: CGFloat = 16
    /// The QR plate: at most 280 pt square, radius 20, its modules inset by the corner markers' 20 pt.
    static let deviceLinkQRMaxSize: CGFloat = 280
    static let deviceLinkQRRadius: CGFloat = 20
    static let deviceLinkQRInset: CGFloat = 20
    /// Show a new code: at least 44 pt tall, radius 14, 18 pt side padding, a 1 pt outline.
    static let deviceLinkButtonHeight: CGFloat = 44
    static let deviceLinkButtonRadius: CGFloat = 14
    static let deviceLinkButtonPadding: CGFloat = 18
    static let deviceLinkButtonBorderWidth: CGFloat = 1
}

/// The link QR's plate and modules (MSGR-32.2-IOS): dark modules on a light plate in BOTH appearances, because the
/// producer phone's scanner (msgr-android's plain ZXing `QRCodeReader`, no inverted-luminance pass) decodes only the
/// normal polarity — an adaptive pair would invert the symbol in one theme and make it unscannable there.
public extension MsgrColor {
    /// The QR plate and its quiet zone: white in both appearances.
    static let deviceLinkQRPlate = Color(hex: 0xFFFFFF)
    /// The QR modules: near-black ink in both appearances.
    static let deviceLinkQRModules = Color(hex: 0x0F1315)
}

/// The linked-device line pinned to the bottom of the iPad sidebar (MSGR-32.2-IOS, design/msgr/iPadMain.dc.html:
/// `margin-top: auto; gap: 10px; padding: 0 8px; font-size: 13px; line-height: 18px`, a 16 pt lock).
public extension MsgrMetric {
    static let sidebarFooterSpacing: CGFloat = 10
    static let sidebarFooterPadding: CGFloat = 8
    static let sidebarFooterIconSize: CGFloat = 16
    static let sidebarFooterLineSpacing: CGFloat = 5
}
