import Foundation

/// The chat row's typing dots as pure functions of elapsed time (MSGR-22.4-IOS, design/msgr/ChatListTyping.dc.html
/// `@keyframes typing-bounce` and `.typing-dot:nth-child`), so the timing the ticket names is pinned by XCTest without
/// a renderer. A typing row evaluates them from ONE `TimelineView(.animation)` that exists only while the row is drawn
/// and typing, so an off-screen row (the List draws none) or a cleared one runs no timeline. Durations and opacities
/// are unitless timing values, so they live here; point sizes come from `ChatListStyle`. The conversation screen's
/// `TypingIndicatorAnimation` has different values (a 4 pt rise, 80 % reduced) and is internal to its module.
enum ChatRowTypingAnimation {
    /// One bounce: rest, rise to the peak, fall back, rest (`typing-bounce 1.2s ease-in-out infinite`).
    static let dotPeriod: TimeInterval = 1.2
    /// Each dot starts this long after the one before it (`nth-child(2)` `.15s`, `nth-child(3)` `.3s`).
    static let dotStagger: TimeInterval = 0.15
    /// The share of the period at which a dot reaches its peak (`30%{transform:translateY(-3px);opacity:1}`).
    static let dotPeakFraction = 0.3
    /// The share of the period from which a dot rests until the cycle repeats (`0%,60%,100%{…opacity:.5}`).
    static let dotRestFraction = 0.6
    /// A dot's opacity at rest and at its peak.
    static let dotRestOpacity = 0.5
    static let dotPeakOpacity = 1.0
    /// Under Reduce Motion the dots are static at 90 % (`prefers-reduced-motion` `.typing-dot{opacity:.9}`).
    static let reducedDotOpacity = 0.9
    /// The preview ↔ typing swap: a fade in from below over 180 ms ease-out (`.swap-in`); none under Reduce Motion.
    static let swapDuration: TimeInterval = 0.18
    /// The dots, numbered as the design numbers them, leading to trailing.
    static let dots = 1 ... 3

    /// Dot `dot` (1, 2 or 3) `time` seconds into the animation: `rise` is the share of its full rise (0 at rest, 1 at
    /// the peak) and `opacity` its opacity. Dot k runs `dotStagger · (k − 1)` behind dot 1 and every dot repeats every
    /// `dotPeriod`; before its delay a dot rests, exactly as the design's `animation-delay`.
    static func dotPhase(dot: Int, at time: TimeInterval) -> ChatRowDotPhase {
        let local = time - dotStagger * Double(dot - 1)
        guard local >= 0 else { return ChatRowDotPhase(rise: 0, opacity: dotRestOpacity) }
        let fraction = local.truncatingRemainder(dividingBy: dotPeriod) / dotPeriod
        let rise: Double = if fraction < dotPeakFraction {
            easeInOut(fraction / dotPeakFraction)
        } else if fraction < dotRestFraction {
            1 - easeInOut((fraction - dotPeakFraction) / (dotRestFraction - dotPeakFraction))
        } else {
            0
        }
        return ChatRowDotPhase(rise: rise, opacity: dotRestOpacity + (dotPeakOpacity - dotRestOpacity) * rise)
    }

    /// A dot's pose: its bounce at `elapsed`, or static at `reducedDotOpacity` under Reduce Motion.
    static func dotPose(dot: Int, elapsed: TimeInterval, reduced: Bool) -> ChatRowDotPhase {
        reduced ? ChatRowDotPhase(rise: 0, opacity: reducedDotOpacity) : dotPhase(dot: dot, at: elapsed)
    }

    /// A symmetric ease-in-out over `0 ... 1` (smoothstep), standing in for CSS `ease-in-out` on each keyframe segment.
    private static func easeInOut(_ progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// One dot's pose at one instant.
struct ChatRowDotPhase: Equatable, Sendable {
    /// The share of the dot's full rise, 0 (on the baseline) … 1 (its peak).
    let rise: Double
    /// The dot's opacity, 0.5 … 1 (0.9 static under Reduce Motion).
    let opacity: Double
}
