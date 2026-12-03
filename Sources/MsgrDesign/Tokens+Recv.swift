import SwiftUI

/// MSGR-27.13-IOS: the received-bubble family's roles (its hexes are Tokens.swift's, from the ticket's design artifact
/// `--recv-1` / `--recv-2` / `--recv-muted`).
/// - `recv1` / `recv2`: the two tones of `recvFade`, each with a light and a dark value.
/// - `recvFade`: received message bubbles only — never the neutral fade of the secondary controls (MSGR-27.12-IOS).
/// - `recvMuted`: meta text on a received bubble (its timestamp); `text` and `recvMuted` stay ≥ 4.5:1 on both tones in
///   both themes (TokensRecvTests).
public extension MsgrColor {
    /// The ONE received-bubble fill: `recv1` at the top-leading corner fading to `recv2` at the bottom-trailing
    /// corner — the same 135° fade as `accentFade`, so the same comparable `MsgrAccentFade` value.
    static let recvFade = MsgrAccentFade(start: recv1, end: recv2)
}
