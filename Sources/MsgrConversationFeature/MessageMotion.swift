import CoreGraphics
import Foundation

/// The send / receive entrance of a new message (MSGR-21.2-IOS, design/msgr/MessageMotion.dc.html) as pure functions
/// of elapsed time, beside `TypingIndicatorAnimation`, so every keyframe the ticket names is pinned by XCTest without a
/// renderer (`MessageMotionTests`). Durations, easings and keyframe fractions are the artboard's CSS constants and
/// live here; distances, scales, opacities and colours come from `ConversationStyle` (+Motion), which maps them to
/// MsgrDesign tokens. `MessageEntranceModifier` evaluates `pose` from ONE `TimelineView(.animation)` per entering
/// row, which exists only while the row's `MessageEntrance` runs; which rows enter at all is `plan(previous:rows:…)`.
///
/// CSS semantics kept: each property is eased between the keyframes that name it (`send-in` moves the transform and
/// opacity 0 % → 100 % but the background and ink 0 % → 55 %; `recv-in` the opacity 0 % → 35 %), with the element's
/// own `animation-timing-function` on every segment, and `animation-fill-mode: both` holds the start pose before a
/// delayed (staggered) start.
enum MessageMotion {
    /// Which entrance a row runs.
    enum Kind: Equatable, Sendable {
        /// Lifts out of the composer field and settles as the accent bubble (`send-in`).
        case send
        /// Rises in from below the composer (`recv-in`).
        case receive
    }

    // MARK: Constants (the artboard's CSS)

    /// `send-in`: `animation-duration: 380ms` (`m.dur`, out).
    static let sendDuration: TimeInterval = 0.38
    /// `recv-in`: `animation-duration: 340ms` (`m.dur`, in).
    static let receiveDuration: TimeInterval = 0.34
    /// `row-grow`: `animation-duration: 280ms` (`m.rowDur`).
    static let rowGrowDuration: TimeInterval = 0.28
    /// `.typing-out{animation:typing-out 140ms ease-in both}`.
    static let typingFadeDuration: TimeInterval = 0.14
    /// Reduce Motion: "A 150 ms fade only" (`fade-only`).
    static let reducedDuration: TimeInterval = 0.15
    /// "Several at once arrive 70 ms apart" (`i * 70`).
    static let stagger: TimeInterval = 0.07
    /// `send-in` 55 %: the fill and ink are the accent bubble's.
    static let sendCrossFadeFraction = 0.55
    /// `recv-in` 35 %: `opacity:1`.
    static let receiveFadeInFraction = 0.35

    /// `.send-in{animation-timing-function:cubic-bezier(.2,.9,.25,1.12)}`: a slight overshoot.
    static let sendCurve = CubicBezier(0.2, 0.9, 0.25, 1.12)
    /// `.recv-in{animation-timing-function:cubic-bezier(.2,.9,.25,1.1)}`: a small spring.
    static let receiveCurve = CubicBezier(0.2, 0.9, 0.25, 1.1)
    /// `.row-grow{animation-timing-function:cubic-bezier(.2,.8,.2,1)}`.
    static let rowGrowCurve = CubicBezier(0.2, 0.8, 0.2, 1)
    /// CSS `ease-in`, the typing row's fade-out.
    static let typingFadeCurve = CubicBezier(0.42, 0, 1, 1)
    /// Reduce Motion (`fade-only`): the artboard's `@keyframes fade-only{from{opacity:0}to{opacity:1}}` declares no
    /// easing of its own — a linear, monotonic 0 → 1 fade over `reducedDuration`, never the overshooting motion curves.
    static let reducedCurve = CubicBezier(0, 0, 1, 1)

    /// How long `kind`'s entrance runs: its bubble's duration (the 280 ms row growth ends inside it), or the 150 ms
    /// fade under Reduce Motion.
    static func duration(_ kind: Kind, reduced: Bool) -> TimeInterval {
        if reduced {
            return reducedDuration
        }
        return kind == .send ? sendDuration : receiveDuration
    }

    /// Whether the entrance is reduced: the system's Reduce Motion, or the DEBUG UI-test override the typing row
    /// already honours (`TypingIndicatorMotion`, `-msgr-ui-test-reduce-motion`) — shared, never duplicated.
    @MainActor
    static func isReduced(system: Bool) -> Bool {
        TypingIndicatorMotion.isReduced(system: system)
    }

    // MARK: Poses

    /// Where a `kind` row is `elapsed` seconds after its entrance started (negative: before a delayed start, held at
    /// the start pose). Reduced: an opacity-only fade, everything else at rest at every instant.
    static func pose(_ kind: Kind, elapsed: TimeInterval, reduced: Bool) -> MessagePose {
        let curve = kind == .send ? sendCurve : receiveCurve
        let progress = share(of: elapsed, over: duration(kind, reduced: reduced))
        guard !reduced else {
            var pose = MessagePose.rest
            pose.opacity = clamped(reducedCurve.value(at: progress))
            return pose
        }
        let eased = curve.value(at: progress)
        let remaining = CGFloat(1 - eased)
        let rowHeight = CGFloat(clamped(rowGrowCurve.value(at: share(of: elapsed, over: rowGrowDuration))))
        switch kind {
        case .send:
            return MessagePose(
                offsetX: ConversationStyle.sendStartOffsetX * remaining,
                offsetY: ConversationStyle.sendStartOffsetY * remaining,
                scaleX: 1 - (1 - ConversationStyle.sendStartScaleX) * remaining,
                scaleY: 1 - (1 - ConversationStyle.sendStartScaleY) * remaining,
                opacity: clamped(1 - (1 - ConversationStyle.sendStartOpacity) * Double(remaining)),
                fillProgress: clamped(curve.value(at: min(progress / sendCrossFadeFraction, 1))),
                cornerProgress: clamped(eased),
                rowHeight: rowHeight
            )
        case .receive:
            let fadeIn = curve.value(at: min(progress / receiveFadeInFraction, 1))
            return MessagePose(
                offsetX: 0,
                offsetY: ConversationStyle.receiveStartOffsetY * remaining,
                scaleX: 1 - (1 - ConversationStyle.receiveStartScale) * remaining,
                scaleY: 1 - (1 - ConversationStyle.receiveStartScale) * remaining,
                opacity: clamped(1 - (1 - ConversationStyle.receiveStartOpacity) * (1 - fadeIn)),
                fillProgress: 1,
                cornerProgress: 1,
                rowHeight: rowHeight
            )
        }
    }

    /// The typing row `elapsed` seconds into its fade-out before a received bubble: opacity 1 → 0 and 6 pt upward on
    /// `ease-in` over 140 ms (`typing-out`); under Reduce Motion it only fades.
    static func typingFadePose(elapsed: TimeInterval, reduced: Bool) -> TypingFadePose {
        let eased = typingFadeCurve.value(at: share(of: elapsed, over: typingFadeDuration))
        return TypingFadePose(
            opacity: clamped(1 - eased),
            offsetY: reduced ? 0 : -ConversationStyle.typingFadeRise * CGFloat(eased)
        )
    }

    // MARK: Helpers

    /// `elapsed` as a share of `duration`, clamped to 0 … 1.
    static func share(of elapsed: TimeInterval, over duration: TimeInterval) -> Double {
        guard duration > 0 else { return 1 }
        return min(max(elapsed / duration, 0), 1)
    }

    private static func clamped(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}

/// One entering row's pose at one instant (`MessageMotion.pose`). `rest` is where every row sits once at rest.
struct MessagePose: Equatable, Sendable {
    /// The bubble's offset from its resting place, in points.
    var offsetX: CGFloat
    var offsetY: CGFloat
    /// The bubble's scale about its bottom-trailing (send) or bottom-leading (receive) corner.
    var scaleX: CGFloat
    var scaleY: CGFloat
    var opacity: Double
    /// How far a sent bubble's fill and ink have cross-faded from the composer field's to the accent bubble's (0 … 1).
    var fillProgress: Double
    /// How far a sent bubble's corners have gone from the field's 15 pt radius to the bubble's own (0 … 1).
    var cornerProgress: Double
    /// The row's height as a share of its measured height (0 … 1): older rows glide up as it opens.
    var rowHeight: CGFloat

    static let rest = MessagePose(
        offsetX: 0,
        offsetY: 0,
        scaleX: 1,
        scaleY: 1,
        opacity: 1,
        fillProgress: 1,
        cornerProgress: 1,
        rowHeight: 1
    )
}

/// The fading typing row's pose (`MessageMotion.typingFadePose`).
struct TypingFadePose: Equatable, Sendable {
    let opacity: Double
    /// Negative: upward, in points.
    let offsetY: CGFloat
}

/// One row's running entrance: its motion and when it starts (the snapshot's arrival plus its stagger / typing-fade
/// delay). Read by `MessageEntranceModifier`; `ConversationModel` drops it once it ended, so a row at rest has none.
struct MessageEntrance: Equatable, Sendable {
    let kind: MessageMotion.Kind
    let start: Date

    /// When the entrance ends (a delayed one runs, at its start pose, until its start).
    func end(reduced: Bool) -> Date {
        start.addingTimeInterval(MessageMotion.duration(kind, reduced: reduced))
    }

    func isRunning(at date: Date, reduced: Bool) -> Bool {
        date < end(reduced: reduced)
    }
}

/// The typing row fading out before a received bubble (MSGR-21.2-IOS): its copy and when the fade started.
struct TypingFade: Equatable, Sendable {
    let text: String
    let start: Date

    var end: Date {
        start.addingTimeInterval(MessageMotion.typingFadeDuration)
    }

    func isRunning(at date: Date) -> Bool {
        date < end
    }
}

/// A CSS `cubic-bezier(x1, y1, x2, y2)` timing function: the curve from (0, 0) to (1, 1) through the two control
/// points, read as "progress of the way" (y, which may overshoot 1) for a share of the time (x, clamped to 0 … 1).
struct CubicBezier: Equatable, Sendable {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }

    /// y for time share `progress`: x(t) = progress is solved for the curve parameter t (Newton's method, then
    /// bisection where the slope is flat, as browsers do), and y(t) is returned.
    func value(at progress: Double) -> Double {
        let x = min(max(progress, 0), 1)
        if x == 0 || x == 1 {
            return x
        }
        return Self.sample(parameter(for: x), y1, y2)
    }

    private func parameter(for x: Double) -> Double {
        var t = x
        for _ in 0 ..< 8 {
            let error = Self.sample(t, x1, x2) - x
            if abs(error) < 1e-12, (0 ... 1).contains(t) {
                return t
            }
            let slope = Self.slope(t, x1, x2)
            guard abs(slope) > 1e-9 else { break }
            t -= error / slope
        }
        var lower = 0.0
        var upper = 1.0
        t = x
        while upper - lower > 1e-12 {
            let value = Self.sample(t, x1, x2)
            if value < x {
                lower = t
            } else {
                upper = t
            }
            t = (lower + upper) / 2
        }
        return t
    }

    /// One coordinate of the curve at parameter t, with end points 0 and 1 and control coordinates p1, p2.
    private static func sample(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }

    private static func slope(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * p1 + 6 * u * t * (p2 - p1) + 3 * t * t * (1 - p2)
    }
}
