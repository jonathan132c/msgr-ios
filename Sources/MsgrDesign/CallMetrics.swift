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
    /// MSGR-8.4-IOS: width of a video call's small draggable self-view. The Call artboard draws only the group grid,
    /// so this is the grid's own-tile width (`(390 - 2·12 - 8) / 2 ≈ 179px`) scaled to about two thirds — one place
    /// to change when a 1:1 video artboard lands.
    static let callSelfViewWidth: CGFloat = 112
    /// Height of the self-view (a 3:4 portrait camera frame).
    static let callSelfViewHeight: CGFloat = 150
    /// Inset of the self-view from the remote tile's edge, where it rests before and after a drag (the caption's
    /// `10px` inset).
    static let callSelfViewInset: CGFloat = 10
    /// The smallest a tile caption may shrink to fit its chip: the artboard's tile captions never shrink.
    static let callCaptionMinScale: CGFloat = 1
    /// MSGR-11.42-IOS: inset of the self-view's caption chip from its edge. No artboard draws a 1:1 video call, and
    /// at the tile caption's `10px` inset and `0 8px` padding the 112 pt self-view leaves only 76 pt for
    /// "Camera off · muted" (about 113 pt in Hanken 13 pt), so the self-view's chip sits closer to the edge.
    static let callSelfViewCaptionInset: CGFloat = 6
    /// Horizontal padding inside the self-view's caption chip (with the inset: 88 pt of text).
    static let callSelfViewCaptionPadding: CGFloat = 6
    /// The smallest the self-view's caption may shrink (it also tightens), so its longest text fits whole.
    static let callSelfViewCaptionMinScale: CGFloat = 0.6
    /// The largest the self-view's caption may grow with Dynamic Type (from the `13px` caption size): the 112 pt
    /// frame cannot grow with the text, and "Camera off · muted" (about 139 pt at 16 pt) still fits the chip's 88 pt
    /// whole at `callSelfViewCaptionMinScale`.
    static let callSelfViewCaptionMaxSize: CGFloat = 16
    /// MSGR-11.42-IOS: the smallest a tile's initials may shrink. The self-view is a fixed 112 × 150 pt frame, but
    /// the initials scale with Dynamic Type (34 pt "You" is about 191 pt wide at the largest accessibility size); half
    /// size keeps them inside the tile on one line.
    static let callTileInitialsMinScale: CGFloat = 0.5
}
