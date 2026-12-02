import SwiftUI

/// MSGR-27.8-IOS: the warn family's roles (its hexes are Tokens.swift's, from design/msgr/Main.dc.html `--warn*`).
/// - `warn`: destructive text and icons on a normal or soft background (Delete folder in the folder menu, Delete
///   <folder>, failure lines) and semantic warning indicators (a missed call, recording).
/// - `warn1` / `warn2`, the same in both themes: the two tones of `warnFade`.
/// - `onWarn`: white text and icons on `warnFade`, in both themes.
/// - `warnSoft`: soft destructive buttons under flat `warn` text (Leave group, Block).
/// - `warnTint`: warning panels under flat `warn` text (Username, Backups).
public extension MsgrColor {
    /// The ONE destructive fill (Main.dc.html `--warn-fade: linear-gradient(135deg, var(--warn-1) 0%, var(--warn-2)
    /// 100%)`): `warn1` at the top-leading corner fading to `warn2` at the bottom-trailing corner — the same 135° fade
    /// as `accentFade` (MSGR-27.7-IOS) with the warn tones, so the same comparable `MsgrAccentFade` value. Every
    /// formerly flat destructive fill (the call screen's End / Decline, the Delete folder confirmation, the linked
    /// device's swipe Unlink) fills with it under `onWarn`, through the shared press style (`msgrPressFill` +
    /// `MsgrPressStyle(paintsLabel: false)`, MSGR-27.1-IOS).
    static let warnFade = MsgrAccentFade(start: warn1, end: warn2)
}
