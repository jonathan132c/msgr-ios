import SwiftUI

/// MSGR-27.7-IOS: the one switch every screen outside Privacy draws (Mark as verified, View once, the invite-link and
/// Admin approval switches). A system `Toggle` can only TINT its on track with a flat colour, so it could never carry
/// the accent fade; this style draws the switch itself — filled with `MsgrColor.accentFade` and an `onAccent` knob
/// trailing when on, a `border` track and `muted` knob leading when off — in the SAME geometry as the system switch it
/// replaces (AC6: size and hit target unchanged): a `systemSwitchWidth` × `systemSwitchHeight` frame trailing the row,
/// vertically centred, and only that frame takes taps — the label does not, exactly as before. The row's height stays
/// the caller's (each surface still applies its own `minHitTarget` frame). VoiceOver reads it as a switch (the
/// `.isToggle` trait, value "1" / "0", the same convention as Privacy's switch rows), so UI tests still find it in
/// `app.switches`.
///
/// MSGR-11.198-IOS: deliberately NOT merged with MsgrSettingsFeature's internal `MsgrSwitchToggleStyle`
/// (PrivacyRowViews.swift). The two differ in geometry — this one keeps the system switch's 51 × 31 pt frame
/// (`MsgrMetric.systemSwitch*`, pinned by AccentSwitchLayoutTests), Privacy's draws the artboard's 48 × 28 track and
/// 22 pt knob in a 48 × 44 hit area (`PrivacySettingsStyle.switch*`) — and in hit region: only this switch's frame
/// takes taps, while Privacy's whole row, label included, is one button. Merging would change that pinned behaviour.
/// The part they share is already shared: `PrivacySettingsStyle.switchTrack(isOn:)` draws `trackFill(isOn:)`.
public struct MsgrAccentSwitchStyle: ToggleStyle, Sendable {
    /// Nonisolated, so the feature styles can hold one as a plain `static let`.
    public nonisolated init() {}

    /// The on / off track fill: the shared accent fade on, `border` off. Privacy's own switch draws this too, so every
    /// switch in the app shares one track fill.
    public nonisolated static func trackFill(isOn: Bool) -> MsgrAccentFill {
        isOn ? .fade(onTrack) : .flat(offTrack)
    }

    /// The on track's fill (compared with `==` by the style tests).
    public nonisolated static let onTrack = MsgrColor.accentFade
    /// The off track's fill.
    public nonisolated static let offTrack = MsgrColor.border
    /// The knob on the fade.
    public static let onKnob = MsgrColor.onAccent
    /// The knob on the off track.
    public static let offKnob = MsgrColor.muted
    /// The switch's drawn frame and its whole hit region: the system switch's.
    public static let switchSize = CGSize(width: MsgrMetric.systemSwitchWidth, height: MsgrMetric.systemSwitchHeight)

    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: MsgrMetric.settingsRowGap) {
            configuration.label
            Spacer(minLength: 0)
            Button {
                configuration.isOn.toggle()
            } label: {
                Self.track(isOn: configuration.isOn)
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .frame(width: Self.switchSize.width, height: Self.switchSize.height)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "1" : "0")
        .accessibilityAction { configuration.isOn.toggle() }
    }

    private static func track(isOn: Bool) -> some View {
        Color.clear
            .frame(width: switchSize.width, height: switchSize.height)
            .msgrPressFill(trackFill(isOn: isOn), in: Capsule())
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? onKnob : offKnob)
                    .frame(width: MsgrMetric.systemSwitchKnobSize, height: MsgrMetric.systemSwitchKnobSize)
                    .padding(MsgrMetric.systemSwitchKnobInset)
            }
            .animation(.easeOut(duration: 0.15), value: isOn)
    }
}
