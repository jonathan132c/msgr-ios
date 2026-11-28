import SwiftUI

/// MSGR-27.7-IOS: the ONE accent-fill style (design/msgr/DesignSystem.dc.html, `--accent-fade:
/// linear-gradient(135deg, var(--accent-1) 0%, var(--accent-2) 100%)`): `accent1` at the top-leading corner fading to
/// `accent2` at the bottom-trailing corner of whatever shape it fills. Every surface that was filled with the flat
/// accent (primary buttons, unread badges, sent bubbles, switches on, checked boxes, selected radio dots, the selected
/// folder chip, the story composer's Post button) fills with `MsgrColor.accentFade`; only progress bars and timers
/// 4 pt tall or less stay flat `accent`. It spells no colour: both tones are Tokens.swift's, so the fade follows the
/// light / dark appearance like them.
///
/// A value type (not `AnyShapeStyle`) so a style constant can still be compared with `==` in the style tests, and so a
/// sent bubble's entrance (MSGR-21.2-IOS) can cross-fade both tones from the composer field's fill.
public struct MsgrAccentFade: ShapeStyle, Hashable, Sendable {
    /// The top-leading tone.
    public let start: Color
    /// The bottom-trailing tone.
    public let end: Color

    public init(start: Color = MsgrColor.accent1, end: Color = MsgrColor.accent2) {
        self.start = start
        self.end = end
    }

    /// The 135° fade: a linear gradient over the filled shape's bounds, `start` at its top-leading corner and `end` at
    /// its bottom-trailing one (UnitPoint's leading / trailing follow the layout direction).
    ///
    /// Known deviation: CSS `135deg` keeps the gradient axis at 45° whatever the box's aspect ratio, while this axis
    /// runs along the shape's own diagonal, so on a wide shape the middle tones sit nearer the trailing end (a 350 × 44
    /// button's top-trailing corner is ~98 % toward `end` here, ~89 % in CSS). The two named corners match exactly. A
    /// fixed 45° axis needs the filled shape's size, which `ShapeStyle.resolve(in:)` is never given.
    public func resolve(in _: EnvironmentValues) -> LinearGradient {
        LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Both tones `progress` (0 … 1) of the way from `color` to this fade's: at 0 a flat `color`, at 1 this fade.
    public func interpolated(from color: Color, progress: Double) -> MsgrAccentFade {
        MsgrAccentFade(
            start: color.msgrInterpolated(to: start, progress: progress),
            end: color.msgrInterpolated(to: end, progress: progress)
        )
    }
}

/// A fill that is either a flat token or the accent fade, as ONE comparable value. The two-way selectors (enabled /
/// disabled, on / off, selected / unselected, incoming / outgoing) return it instead of `AnyShapeStyle`, so a style
/// test can assert which constant each branch draws.
public enum MsgrAccentFill: ShapeStyle, Hashable, Sendable {
    /// A flat token.
    case flat(Color)
    /// The shared accent fade.
    case fade(MsgrAccentFade)

    /// A flat token resolves to a two-stop gradient of that one colour, so both cases resolve to one style type.
    public func resolve(in environment: EnvironmentValues) -> LinearGradient {
        switch self {
        case let .flat(color):
            LinearGradient(colors: [color, color], startPoint: .topLeading, endPoint: .bottomTrailing)
        case let .fade(fade):
            fade.resolve(in: environment)
        }
    }
}

public extension MsgrColor {
    /// The shared accent fill (`MsgrAccentFade`): `accent1` → `accent2`, top-leading to bottom-trailing.
    static let accentFade = MsgrAccentFade()
}

public extension MsgrMetric {
    /// MSGR-27.7-IOS: the system switch (`UISwitch`) the shared accent switch replaces is a fixed 51 × 31 pt control,
    /// a 27 pt knob 2 pt inside its track, and only that frame takes taps (not the label). `MsgrAccentSwitchStyle`
    /// keeps exactly this frame and hit region, so swapping the tint for the fade changes no size or hit area.
    static let systemSwitchWidth: CGFloat = 51
    /// Height of the system switch (and of its hit region).
    static let systemSwitchHeight: CGFloat = 31
    /// Side of the system switch's knob.
    static let systemSwitchKnobSize: CGFloat = 27
    /// Inset between the system switch's track and its knob.
    static let systemSwitchKnobInset: CGFloat = 2
}
