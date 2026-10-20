import CoreGraphics

/// The call screen's sizes (design/msgr/Call.dc.html, MSGR-8.3-IOS). Its colors stay in Tokens.swift with the rest of
/// the palette; these live beside it only to keep that file within the length limit.
public extension MsgrMetric {
    /// The artboard's outer padding (`padding: 56px 12px 24px 12px`): sides and bottom; the top is the safe area.
    static let callScreenInset: CGFloat = 12
    /// Bottom padding of the call screen.
    static let callScreenBottomInset: CGFloat = 24
    /// Gap between the header, the tiles and the control bar (`gap: 12px`).
    static let callScreenGap: CGFloat = 12
    /// Height of the call header (`height: 52px`).
    static let callHeaderHeight: CGFloat = 52
    /// Gap between the header's controls (`gap: 8px`).
    static let callHeaderGap: CGFloat = 8
    /// The peer name in the header (Bricolage 700, `20px`).
    static let callTitleSize: CGFloat = 20
    /// Gap between the status line's lock glyph and its text (`gap: 5px`).
    static let callStatusGap: CGFloat = 5
    /// Side of the status line's lock glyph (`13px`).
    static let callStatusIconSize: CGFloat = 13
    /// Gap between the tiles (`gap: 8px`).
    static let callTileGap: CGFloat = 8
    /// Corner radius of a tile (`border-radius: 22px`).
    static let callTileCornerRadius: CGFloat = 22
    /// A tile's initials (Bricolage 700, `34px`).
    static let callTileInitialsSize: CGFloat = 34
    /// Inset of a tile's caption chip from the tile edge (`left: 10px; bottom: 10px`).
    static let callCaptionInset: CGFloat = 10
    /// Height of a tile's caption chip (`height: 24px`).
    static let callCaptionHeight: CGFloat = 24
    /// Horizontal padding inside a caption chip (`padding: 0 8px`).
    static let callCaptionPadding: CGFloat = 8
    /// Corner radius of a caption chip (`border-radius: 8px`).
    static let callCaptionCornerRadius: CGFloat = 8
    /// Padding inside the control bar (`padding: 8px`).
    static let callBarPadding: CGFloat = 8
    /// Corner radius of the control bar (`border-radius: 26px`).
    static let callBarCornerRadius: CGFloat = 26
    /// Side of a control button (`52px`; above `minHitTarget`).
    static let callControlSize: CGFloat = 52
    /// Corner radius of a control button (`border-radius: 18px`).
    static let callControlCornerRadius: CGFloat = 18
    /// Horizontal padding of the End button (`padding: 0 20px`).
    static let callEndPadding: CGFloat = 20
}
