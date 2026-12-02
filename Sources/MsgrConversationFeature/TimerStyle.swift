import MsgrDesign
import SwiftUI

/// Every visual value the Timer screen draws with (design/msgr/Timer.dc.html, MSGR-5.3-IOS), mapped to MsgrDesign
/// tokens only — no literal color or size is spelled here, so a design-system swap is a change to this file or to
/// Tokens.swift. `TimerStyleTests` pins the values the acceptance criteria name (the selected row's accent ring and
/// dot on `timerSelectedFill`, the inactive ring).
public enum TimerStyle {
    // MARK: Screen

    public static let screenBackground = MsgrColor.background
    public static let screenPadding = MsgrMetric.screenPadding
    public static let screenGap = MsgrMetric.timerScreenGap
    public static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header

    public static let headerHeight = MsgrMetric.navHeaderHeight
    public static let headerInset = MsgrMetric.navHeaderInset
    public static let headerGap = MsgrMetric.navHeaderGap
    public static let headerForeground = MsgrColor.text
    public static let backIconSize = MsgrMetric.iconSize
    public static let titleSize = MsgrMetric.navTitleSize
    public static let titleTracking = MsgrMetric.navTitleTracking

    // MARK: Explainer

    public static let explanation = MsgrColor.muted
    public static let explanationSize = MsgrMetric.bodySize

    // MARK: Radio list

    public static let listFill = MsgrColor.surface
    public static let listCornerRadius = MsgrMetric.timerListCornerRadius
    public static let rowHeight = MsgrMetric.timerRowHeight
    public static let rowPadding = MsgrMetric.timerRowPadding
    /// The 1 px rule under each row (`border-bottom: 1px solid #0F1315`, the screen background).
    public static let rowDivider = MsgrColor.background
    public static let rowDividerHeight = MsgrMetric.hairline
    public static let rowLabel = MsgrColor.text
    public static let rowLabelSize = MsgrMetric.bodySize
    public static let ringSize = MsgrMetric.timerRingSize
    public static let ringWidth = MsgrMetric.timerRingWidth

    /// A row's fill: `timerSelectedFill` when selected, none otherwise.
    public static func rowFill(isSelected: Bool) -> Color {
        isSelected ? MsgrColor.timerSelectedFill : MsgrColor.transparent
    }

    /// A row's ring: the accent when selected, `timerInactiveRing` otherwise.
    public static func ring(isSelected: Bool) -> Color {
        isSelected ? MsgrColor.accent : MsgrColor.timerInactiveRing
    }

    /// The selected radio's dot: the shared accent fade (MSGR-27.7-IOS).
    public static let selectedDot = MsgrColor.accentFade
    /// The unselected radio's centre: empty.
    public static let unselectedDot = MsgrColor.transparent

    /// The ring's centre: the accent-fade dot when selected, empty otherwise.
    public static func dot(isSelected: Bool) -> MsgrAccentFill {
        isSelected ? .fade(selectedDot) : .flat(unselectedDot)
    }

    // MARK: Footnotes

    public static let footnoteBorder = MsgrColor.border
    public static let footnoteCornerRadius = MsgrMetric.timerFootnoteCornerRadius
    public static let footnoteVerticalPadding = MsgrMetric.timerFootnoteVerticalPadding
    public static let footnoteHorizontalPadding = MsgrMetric.timerFootnoteHorizontalPadding
    public static let footnoteGap = MsgrMetric.timerFootnoteGap
    public static let footnoteLabelWidth = MsgrMetric.timerFootnoteLabelWidth
    public static let footnoteLabel = MsgrColor.accent
    public static let footnoteText = MsgrColor.muted
    public static let footnoteSize = MsgrMetric.timerFootnoteTextSize
    public static let failure = MsgrColor.warn

    // MARK: Picker

    public static let pickerAction = MsgrColor.accent

    /// Set's text: the accent while enabled, muted while disabled (`MsgrPressStyle` neither tints nor dims).
    public static func pickerActionForeground(isEnabled: Bool) -> Color {
        isEnabled ? pickerAction : MsgrColor.muted
    }

    // MARK: Type

    /// The title (Bricolage 700, 26 pt).
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: titleSize)
    }

    /// The explainer (Hanken 400, 15 pt).
    static var explanationFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: explanationSize)
    }

    /// A row label: Hanken 600 when selected, 400 otherwise (the artboard's `font-weight`).
    static func rowFont(isSelected: Bool) -> Font {
        MsgrFont.scaled(isSelected ? MsgrFont.bodySemiBold : MsgrFont.bodyRegular, size: rowLabelSize)
    }

    /// A footnote's accent label (Hanken 600, 14 pt).
    static var footnoteLabelFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: footnoteSize)
    }

    /// A footnote's text (Hanken 400, 14 pt).
    static var footnoteFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: footnoteSize)
    }
}
