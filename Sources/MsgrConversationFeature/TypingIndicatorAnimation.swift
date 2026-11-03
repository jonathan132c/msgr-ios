import Foundation

/// The typing row's motion as pure functions of elapsed time (MSGR-4.17-IOS, design/msgr/Conversation.dc.html
/// `@keyframes typing-bounce` / `typing-shimmer`), so the timing the ticket names is pinned by XCTest without a
/// renderer. `TypingIndicatorView` evaluates both from ONE `TimelineView(.animation)`, so the three dots and the
/// shimmer stay in step. Durations, opacities and the gradient geometry are unitless timing values, not sizes or
/// colours, so they live here rather than in MsgrDesign; point sizes come from `ConversationStyle`.
enum TypingIndicatorAnimation {
    // MARK: Dots

    /// One bounce of a dot: rest, rise to the peak, fall back, rest (`typing-bounce 1.2s ease-in-out infinite`).
    static let dotPeriod: TimeInterval = 1.2
    /// Each dot starts this long after the one before it (`nth-child(2)` `.15s`, `nth-child(3)` `.3s`).
    static let dotStagger: TimeInterval = 0.15
    /// The share of the period at which a dot reaches its peak (`30%{transform:translateY(-4px);opacity:1}`).
    static let dotPeakFraction = 0.3
    /// The share of the period from which a dot rests until the cycle repeats (`0%,60%,100%{…opacity:.5}`).
    static let dotRestFraction = 0.6
    /// A dot's opacity at rest and at its peak.
    static let dotRestOpacity = 0.5
    static let dotPeakOpacity = 1.0
    /// Under Reduce Motion the dots are static at 80 % (`prefers-reduced-motion` `.typing-dot{opacity:.8}`).
    static let reducedDotOpacity = 0.8
    /// The dots, numbered as the design numbers them, leading to trailing.
    static let dots = 1 ... 3

    /// Where dot `dot` (1, 2 or 3) is `time` seconds into the animation: `rise` is the share of its full rise
    /// (0 at rest, 1 at the peak) and `opacity` its opacity. Dot k runs `dotStagger · (k − 1)` behind dot 1, and every
    /// dot repeats every `dotPeriod`. Before its delay a dot is at rest, exactly as the design's `animation-delay`.
    static func dotPhase(dot: Int, at time: TimeInterval) -> TypingDotPhase {
        let local = time - dotStagger * Double(dot - 1)
        let fraction = wrapped(local, period: dotPeriod) / dotPeriod
        let rise: Double = if fraction < dotPeakFraction {
            easeInOut(fraction / dotPeakFraction)
        } else if fraction < dotRestFraction {
            1 - easeInOut((fraction - dotPeakFraction) / (dotRestFraction - dotPeakFraction))
        } else {
            0
        }
        return TypingDotPhase(rise: rise, opacity: dotRestOpacity + (dotPeakOpacity - dotRestOpacity) * rise)
    }

    // MARK: Shimmer

    /// One sweep of the highlight across the text (`typing-shimmer 1.8s linear infinite`).
    static let shimmerPeriod: TimeInterval = 1.8
    /// The gradient is this many text widths wide (`background-size: 250% 100%`).
    static let shimmerGradientWidth = 2.5
    /// The gradient's leading edge at the start of a sweep, in text widths: `background-position: 100%` places a
    /// 2.5-wide gradient at −1.5, so its highlight (at 50 %) sits just before the text's leading edge.
    static let shimmerStartOffset = -1.5
    /// How far the gradient travels in one sweep, in text widths: `100%` → `-50%` moves it from −1.5 to +0.75.
    static let shimmerTravel = 2.25

    /// The gradient's leading edge, in text widths from the text's leading edge, `time` seconds into the animation:
    /// it moves linearly leading → trailing from `shimmerStartOffset` and returns to it every `shimmerPeriod`.
    static func shimmerOffset(at time: TimeInterval) -> Double {
        shimmerStartOffset + shimmerTravel * wrapped(time, period: shimmerPeriod) / shimmerPeriod
    }

    // MARK: Helpers

    /// `time` folded into `0 ..< period`, for negative times too.
    private static func wrapped(_ time: TimeInterval, period: TimeInterval) -> TimeInterval {
        let remainder = time.truncatingRemainder(dividingBy: period)
        return remainder < 0 ? remainder + period : remainder
    }

    /// A symmetric ease-in-out over `0 ... 1` (smoothstep), standing in for CSS `ease-in-out` on each keyframe segment.
    private static func easeInOut(_ progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// One dot's pose at one instant (`TypingIndicatorAnimation.dotPhase(dot:at:)`).
struct TypingDotPhase: Equatable, Sendable {
    /// The share of the dot's full rise, 0 (at rest on the baseline) … 1 (at its peak).
    let rise: Double
    /// The dot's opacity, `dotRestOpacity` … `dotPeakOpacity`.
    let opacity: Double
}
