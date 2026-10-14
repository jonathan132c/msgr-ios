import CoreGraphics

/// The Disappearing messages screen's sizes (design/msgr/Timer.dc.html, MSGR-5.3-IOS). Its colors stay in
/// Tokens.swift with the rest of the palette; these live beside it only to keep that file within the length limit.
public extension MsgrMetric {
    /// Gap between the Timer screen's blocks (the artboard's column `gap: 14px`).
    static let timerScreenGap: CGFloat = 14
    /// Height of a timer radio row (`height: 50px`; above `minHitTarget`).
    static let timerRowHeight: CGFloat = 50
    /// Horizontal padding inside a timer radio row (`padding: 0 16px`).
    static let timerRowPadding: CGFloat = 16
    /// Side of a timer row's radio ring (`22px`).
    static let timerRingSize: CGFloat = 22
    /// Stroke of a timer row's radio ring (`2px solid`).
    static let timerRingWidth: CGFloat = 2
    /// Corner radius of the radio list (`border-radius: 20px`).
    static let timerListCornerRadius: CGFloat = 20
    /// Corner radius of the footnotes panel (`border-radius: 16px`).
    static let timerFootnoteCornerRadius: CGFloat = 16
    /// Vertical padding inside the footnotes panel (`padding: 14px 16px`).
    static let timerFootnoteVerticalPadding: CGFloat = 14
    /// Horizontal padding inside the footnotes panel.
    static let timerFootnoteHorizontalPadding: CGFloat = 16
    /// Gap between footnote lines and between a footnote's label and text (`gap: 10px`).
    static let timerFootnoteGap: CGFloat = 10
    /// Width of a footnote's accent label column (`width: 64px`).
    static let timerFootnoteLabelWidth: CGFloat = 64
    /// The footnotes' text (`font-size: 14px`).
    static let timerFootnoteTextSize: CGFloat = 14
}
