import SwiftUI

/// MSGR-27.12-IOS: the neutral family's roles (its hexes are Tokens.swift's, from design/msgr/DesignSystem.dc.html
/// `--neutral-1` / `--neutral-2`).
/// - `neutral1` / `neutral2`: the two tones of `neutralFade`, each with a light and a dark value.
/// - `neutralFade`: secondary controls (buttons, chips and icon buttons formerly filled with `surface`, `surface2` or
///   `raised`; outlined chips and secondary buttons keep their border), received message bubbles and tappable cards
///   (the contact profile's call shortcuts, the pinned-message bar).
/// - Rows, menu cards, search fields, avatar tints and the selected chip keep their own fills; `text` and `muted`
///   stay ≥ 4.5:1 on both tones in both themes (TokensAppearanceTests).
public extension MsgrColor {
    /// The ONE neutral fill (DesignSystem.dc.html `--neutral-fade: linear-gradient(135deg, var(--neutral-1) 0%,
    /// var(--neutral-2) 100%)`): `neutral1` at the top-leading corner fading to `neutral2` at the bottom-trailing
    /// corner — the same 135° fade as `accentFade` (MSGR-27.7-IOS) with the neutral tones, so the same comparable
    /// `MsgrAccentFade` value.
    static let neutralFade = MsgrAccentFade(start: neutral1, end: neutral2)
}

/// A secondary control's fill: `MsgrColor.neutralFade` while the control is enabled, and its former flat token while
/// it is disabled — a disabled control never fades (MSGR-27.12-IOS). It reads the drawing view's `isEnabled`
/// environment (set by `.disabled(_:)`), so a control's disabled state needs no second code path; `fill(isEnabled:)`
/// names the branch as a comparable `MsgrAccentFill` for the style tests.
public struct MsgrNeutralFill: ShapeStyle, Hashable, Sendable {
    /// The fade drawn while enabled.
    public let fade: MsgrAccentFade
    /// The flat token drawn while disabled.
    public let disabled: Color

    public init(disabled: Color, fade: MsgrAccentFade = MsgrColor.neutralFade) {
        self.fade = fade
        self.disabled = disabled
    }

    /// The fill for a control that is (or is not) enabled.
    public func fill(isEnabled: Bool) -> MsgrAccentFill {
        isEnabled ? .fade(fade) : .flat(disabled)
    }

    public func resolve(in environment: EnvironmentValues) -> LinearGradient {
        fill(isEnabled: environment.isEnabled).resolve(in: environment)
    }
}
