import MsgrDesign
import SwiftUI

// MARK: - Message entrance (MSGR-21.2-IOS)

/// Every visual value of the send / receive entrance (design/msgr/MessageMotion.dc.html `@keyframes send-in` /
/// `recv-in` / `typing-out`), mapped to MsgrDesign tokens like the rest of `ConversationStyle`. The timing lives in
/// `MessageMotion`; the distances, scales and opacities are `MsgrMetric` tokens (Tokens+Motion.swift), and no colour
/// is spelled: a sent bubble starts in the composer field's own `fieldFill` / `fieldText` / 15 pt radius and
/// settles as the `outgoingFill` / `outgoingText` bubble.
extension ConversationStyle {
    /// A sent bubble starts 56 pt left of and 74 pt below its resting place, where the composer field is.
    static let sendStartOffsetX = -MsgrMetric.messageSendStartOffsetX
    static let sendStartOffsetY = MsgrMetric.messageSendStartOffsetY
    /// …scaled 0.90 × 0.82 about its bottom-trailing corner (`scale(.9,.82)`, `transform-origin: 100% 100%`)…
    static let sendStartScaleX = MsgrMetric.messageSendStartScaleX
    static let sendStartScaleY = MsgrMetric.messageSendStartScaleY
    static let sendAnchor = UnitPoint.bottomTrailing
    /// …at opacity 0.9 (`send-in` 0%: `opacity:.9`)…
    static let sendStartOpacity = MsgrMetric.messageSendStartOpacity
    /// …in the composer field's fill, ink and radius (`background:var(--surface); color:var(--text);
    /// border-radius:15px`).
    static let sendStartFill = fieldFill
    static let sendStartInk = fieldText
    static let sendStartCornerRadius = composerCornerRadius

    /// A received bubble starts 96 pt below its resting place at scale 0.94 about its bottom-leading corner
    /// (`translateY(96px) scale(.94)`, `transform-origin: 0% 100%`), at opacity 0.
    static let receiveStartOffsetY = MsgrMetric.messageReceiveStartOffset
    static let receiveStartScale = MsgrMetric.messageReceiveStartScale
    static let receiveAnchor = UnitPoint.bottomLeading
    static let receiveStartOpacity = MsgrMetric.messageReceiveStartOpacity

    /// The typing row rises 6 pt as it fades out before a received bubble (`typing-out`).
    static let typingFadeRise = MsgrMetric.typingFadeRise

    /// The sent bubble's fill `progress` (0 … 1) of the way from the field's to the accent bubble's: both tones of the
    /// accent fade (MSGR-27.7-IOS) cross-fade from the field's fill, so it lands on exactly `outgoingFill`.
    static func sendEntranceFill(progress: Double) -> MsgrAccentFade {
        outgoingFill.interpolated(from: sendStartFill, progress: progress)
    }

    /// A bubble's fill: `incomingFill`, or the sent bubble's accent fade — its entrance's cross-fade while one runs.
    static func bubbleFill(outgoing: Bool, entrance: MessageEntranceLook?) -> AnyShapeStyle {
        outgoing ? AnyShapeStyle(entrance?.fill ?? outgoingFill) : AnyShapeStyle(incomingFill)
    }

    /// The sent bubble's body ink `progress` of the way from the field's text to the accent bubble's.
    static func sendEntranceInk(progress: Double) -> Color {
        sendStartInk.msgrInterpolated(to: outgoingText, progress: progress)
    }

    /// The sent bubble's status caption ink `progress` of the way from the field's text to the accent bubble's muted
    /// status ink, so the caption reads on the field's fill as it lifts out of the composer.
    static func sendEntranceStatusInk(progress: Double) -> Color {
        sendStartInk.msgrInterpolated(to: outgoingStatus, progress: progress)
    }

    /// The sent bubble's quote fill `progress` of the way from the quote-on-surface fill (the field's own surface) to
    /// the quote-on-accent fill.
    static func sendEntranceQuoteFill(progress: Double) -> Color {
        quoteOnSurfaceFill.msgrInterpolated(to: quoteOnAccentFill, progress: progress)
    }

    /// A corner's radius `progress` of the way from the field's 15 pt to the bubble's own `radius`.
    static func sendEntranceCornerRadius(_ radius: CGFloat, progress: Double) -> CGFloat {
        sendStartCornerRadius + (radius - sendStartCornerRadius) * CGFloat(min(max(progress, 0), 1))
    }
}
