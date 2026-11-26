import CoreGraphics

/// The Username screen's metrics (design/msgr/Username.dc.html). Kept beside Tokens.swift only for that file's
/// length limit (MSGR-25.4-IOS moved them here when the palette gained its light variants); it spells no colour.
public extension MsgrMetric {
    /// Gap between the Username screen's blocks (the artboard's column `gap: 16px`).
    static let usernameScreenGap: CGFloat = 16
    /// Gap between the Your username label, the field and the explanation (`gap: 6px`).
    static let usernameFieldLabelGap: CGFloat = 6
    /// Height of the username field.
    static let usernameFieldHeight: CGFloat = 56
    /// Corner radius of the username field (and of the warning panel, which shares it).
    static let usernameFieldCornerRadius: CGFloat = 16
    /// Horizontal padding inside the username field.
    static let usernameFieldPadding: CGFloat = 16
    /// The field's nickname and suffix (JetBrains Mono 500).
    static let usernameFieldTextSize: CGFloat = 18
    /// Corner radius of the accent card holding the QR code and link.
    static let usernameCardCornerRadius: CGFloat = 24
    /// Padding inside the accent card.
    static let usernameCardPadding: CGFloat = 20
    /// Gap between the card's QR tile, link line and buttons.
    static let usernameCardGap: CGFloat = 14
    /// Side of the QR tile.
    static let usernameQRSize: CGFloat = 168
    /// Corner radius of the QR tile.
    static let usernameQRCornerRadius: CGFloat = 16
    /// Inset between the QR tile's edge and the symbol (the artboard's finder squares sit 14 px in).
    static let usernameQRInset: CGFloat = 14
    /// The card's link line (JetBrains Mono 500).
    static let usernameLinkSize: CGFloat = 14
    /// Gap between the card's Share link and Copy buttons.
    static let usernameCardButtonGap: CGFloat = 8
    /// Corner radius of the card's buttons.
    static let usernameCardButtonCornerRadius: CGFloat = 14
    /// Padding inside the warning panel.
    static let usernameWarningPadding: CGFloat = 14
    /// Gap between the warning panel's icon and its text.
    static let usernameWarningGap: CGFloat = 12
    /// The warning panel's text.
    static let usernameWarningTextSize: CGFloat = 14
    /// Height of the footer's Reset link and QR code and Delete username buttons.
    static let usernameFooterButtonHeight: CGFloat = 48
    /// Corner radius of the footer buttons.
    static let usernameFooterButtonCornerRadius: CGFloat = 16
    /// Gap between the footer buttons.
    static let usernameFooterGap: CGFloat = 4
}
