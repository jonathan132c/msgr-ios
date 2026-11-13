import CoreGraphics

/// The message entrance's distances, scales and opacities (MSGR-21.2-IOS, design/msgr/MessageMotion.dc.html
/// `@keyframes send-in`, `recv-in` and `typing-out`). Kept beside Tokens.swift only for that file's length limit; it
/// spells no colour — the send entrance's start fill, ink and radius are the composer field's existing `surface` /
/// `text` / `composerCornerRadius`.
public extension MsgrMetric {
    /// How far left of its resting place a sent bubble starts, under the composer field (`send-in` 0%:
    /// `translate(-56px, …)`).
    static let messageSendStartOffsetX: CGFloat = 56
    /// How far below its resting place a sent bubble starts (`send-in` 0%: `translate(…, 74px)`).
    static let messageSendStartOffsetY: CGFloat = 74
    /// How far below its resting place a received bubble starts (`recv-in` 0%: `translateY(96px)`).
    static let messageReceiveStartOffset: CGFloat = 96
    /// How far the typing row rises as it fades out before a received bubble (`typing-out`: `translateY(-6px)`).
    static let typingFadeRise: CGFloat = 6

    /// A sent bubble's start scale (`send-in` 0%: `scale(.9, .82)`), horizontal…
    static let messageSendStartScaleX: CGFloat = 0.9
    /// …and vertical.
    static let messageSendStartScaleY: CGFloat = 0.82
    /// A sent bubble's start opacity (`send-in` 0%: `opacity: .9`).
    static let messageSendStartOpacity: Double = 0.9
    /// A received bubble's start scale (`recv-in` 0%: `scale(.94)`).
    static let messageReceiveStartScale: CGFloat = 0.94
    /// A received bubble's start opacity (`recv-in` 0%: `opacity: 0`).
    static let messageReceiveStartOpacity: Double = 0
}
