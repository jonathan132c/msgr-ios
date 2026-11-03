@testable import MsgrConversationFeature
import SwiftUI
import XCTest

/// MSGR-4.17-IOS: the typing row's motion as pure functions of time (`TypingIndicatorAnimation`), against the design's
/// keyframes (design/msgr/Conversation.dc.html: `typing-bounce 1.2s` with 0.15 s / 0.3 s delays, `typing-shimmer 1.8s
/// linear`), plus the static values Reduce Motion draws.
@MainActor
final class TypingIndicatorAnimationTests: XCTestCase {
    private let accuracy = 1e-9
    /// One dot period sampled every 10 ms.
    private var grid: [TimeInterval] {
        (0 ..< 120).map { Double($0) * 0.01 }
    }

    // MARK: Dots (AC: sampled at 0, 0.15 and 0.3 s; peaks in order; repeats at 1.2 s)

    func testEachDotRunsTheFirstDotsBounceItsStaggerLater() {
        for time in grid {
            let first = TypingIndicatorAnimation.dotPhase(dot: 1, at: time)
            let second = TypingIndicatorAnimation.dotPhase(dot: 2, at: time + 0.15)
            let third = TypingIndicatorAnimation.dotPhase(dot: 3, at: time + 0.3)
            XCTAssertEqual(second.rise, first.rise, accuracy: accuracy, "dot 2 at \(time) + 0.15 s")
            XCTAssertEqual(third.rise, first.rise, accuracy: accuracy, "dot 3 at \(time) + 0.3 s")
            XCTAssertEqual(second.opacity, first.opacity, accuracy: accuracy)
            XCTAssertEqual(third.opacity, first.opacity, accuracy: accuracy)
        }
    }

    func testSampledAtTheirStartTimesTheDotsLeaveRestInOrder() {
        // Each dot starts its bounce at its own delay (0, 0.15, 0.3 s): at rest there, rising just after.
        for (dot, start) in [(1, 0.0), (2, 0.15), (3, 0.3)] {
            XCTAssertEqual(TypingIndicatorAnimation.dotPhase(dot: dot, at: start).rise, 0, accuracy: accuracy)
            XCTAssertGreaterThan(TypingIndicatorAnimation.dotPhase(dot: dot, at: start + 0.05).rise, 0, "dot \(dot)")
        }
        // At 0.15 s dot 1 is rising while dots 2 and 3 still rest; at 0.3 s dot 2 has joined, dot 3 just starts.
        XCTAssertGreaterThan(TypingIndicatorAnimation.dotPhase(dot: 1, at: 0.15).rise, 0)
        XCTAssertEqual(TypingIndicatorAnimation.dotPhase(dot: 2, at: 0.15).rise, 0, accuracy: accuracy)
        XCTAssertEqual(TypingIndicatorAnimation.dotPhase(dot: 3, at: 0.15).rise, 0, accuracy: accuracy)
        XCTAssertGreaterThan(TypingIndicatorAnimation.dotPhase(dot: 2, at: 0.3).rise, 0)
        XCTAssertEqual(TypingIndicatorAnimation.dotPhase(dot: 3, at: 0.3).rise, 0, accuracy: accuracy)
    }

    func testTheDotsReachTheirHighestOffsetInOrder() throws {
        func peak(_ dot: Int) throws -> TimeInterval {
            try XCTUnwrap(grid.max {
                TypingIndicatorAnimation.dotPhase(dot: dot, at: $0).rise
                    < TypingIndicatorAnimation.dotPhase(dot: dot, at: $1).rise
            })
        }
        let peaks = try [peak(1), peak(2), peak(3)]
        XCTAssertEqual(peaks[0], 0.36, accuracy: 0.005, "dot 1 peaks at 30 % of 1.2 s")
        XCTAssertEqual(peaks[1] - peaks[0], 0.15, accuracy: 0.005, "dot 2 peaks 0.15 s after dot 1")
        XCTAssertEqual(peaks[2] - peaks[0], 0.3, accuracy: 0.005, "dot 3 peaks 0.3 s after dot 1")
        for dot in TypingIndicatorAnimation.dots {
            let top = try TypingIndicatorAnimation.dotPhase(dot: dot, at: peak(dot))
            XCTAssertEqual(top.rise, 1, accuracy: 1e-3, "dot \(dot) reaches its full rise")
            XCTAssertEqual(top.opacity, 1, accuracy: 1e-3, "dot \(dot) is opaque at its peak")
        }
    }

    func testTheBounceRepeatsEvery1Point2Seconds() {
        for dot in TypingIndicatorAnimation.dots {
            for time in grid {
                let now = TypingIndicatorAnimation.dotPhase(dot: dot, at: time)
                let later = TypingIndicatorAnimation.dotPhase(dot: dot, at: time + 1.2)
                let muchLater = TypingIndicatorAnimation.dotPhase(dot: dot, at: time + 12)
                XCTAssertEqual(later.rise, now.rise, accuracy: 1e-6, "dot \(dot) at \(time)")
                XCTAssertEqual(muchLater.rise, now.rise, accuracy: 1e-6, "dot \(dot) at \(time) + 10 periods")
            }
        }
        // Not a shorter period: half a cycle in, dot 1 is elsewhere.
        XCTAssertNotEqual(
            TypingIndicatorAnimation.dotPhase(dot: 1, at: 0.3).rise,
            TypingIndicatorAnimation.dotPhase(dot: 1, at: 0.9).rise
        )
    }

    func testOpacityRunsFromHalfToFullAndBackAndRestsBetween() {
        let opacities = grid.map { TypingIndicatorAnimation.dotPhase(dot: 1, at: $0).opacity }
        XCTAssertEqual(opacities.min() ?? 0, 0.5, accuracy: accuracy)
        XCTAssertEqual(opacities.max() ?? 0, 1, accuracy: 1e-3)
        // From 60 % of the period on, the dot rests on the baseline at 50 %.
        let rest = TypingIndicatorAnimation.dotPhase(dot: 1, at: 1.0)
        XCTAssertEqual(rest, TypingDotPhase(rise: 0, opacity: 0.5))
    }

    // MARK: Shimmer (AC: differs at 0 vs 0.9 s, back at the start at 1.8 s)

    func testTheShimmerMovesAndReturnsToItsStartEvery1Point8Seconds() {
        let start = TypingIndicatorAnimation.shimmerOffset(at: 0)
        XCTAssertNotEqual(TypingIndicatorAnimation.shimmerOffset(at: 0.9), start, "the gradient did not move")
        XCTAssertEqual(TypingIndicatorAnimation.shimmerOffset(at: 1.8), start, accuracy: 1e-9)
        for time in grid {
            XCTAssertEqual(
                TypingIndicatorAnimation.shimmerOffset(at: time + 1.8),
                TypingIndicatorAnimation.shimmerOffset(at: time),
                accuracy: 1e-9,
                "at \(time)"
            )
        }
    }

    func testTheShimmerSweepsLinearlyLeadingToTrailing() {
        let samples = (0 ..< 180).map { TypingIndicatorAnimation.shimmerOffset(at: Double($0) * 0.01) }
        let steps = zip(samples, samples.dropFirst()).map { $1 - $0 }
        XCTAssertTrue(steps.allSatisfy { $0 > 0 }, "the highlight reversed within a sweep")
        let first = steps.first ?? 0
        XCTAssertTrue(steps.allSatisfy { abs($0 - first) < 1e-9 }, "the sweep is not linear")
        // The design's 100% -> -50% background-position: the 2.5-wide gradient from -1.5 to +0.75 text widths, so the
        // highlight (its 50 % stop) starts just before the text and ends past it.
        XCTAssertEqual(TypingIndicatorAnimation.shimmerOffset(at: 0), -1.5, accuracy: accuracy)
        XCTAssertEqual(TypingIndicatorAnimation.shimmerOffset(at: 0.9), -0.375, accuracy: accuracy)
        XCTAssertEqual(TypingIndicatorAnimation.shimmerGradientWidth, 2.5)
    }

    // MARK: Reduce Motion

    func testReduceMotionDrawsStaticDotsAt80PercentAndPlainMutedText() {
        for dot in TypingIndicatorAnimation.dots {
            for time in [0, 0.36, 0.7, 5.0] {
                XCTAssertEqual(
                    TypingIndicatorView.dotPose(dot: dot, elapsed: time, reduced: true),
                    TypingDotPhase(rise: 0, opacity: 0.8),
                    "dot \(dot) moved under Reduce Motion at \(time)"
                )
            }
        }
        XCTAssertEqual(
            TypingIndicatorView.dotPose(dot: 1, elapsed: 0.36, reduced: false),
            TypingIndicatorAnimation.dotPhase(dot: 1, at: 0.36)
        )
        XCTAssertEqual(TypingIndicatorAnimation.reducedDotOpacity, 0.8)
    }

    func testTheReducedMotionOverrideIsOredWithTheSystemSetting() {
        defer { TypingIndicatorMotion.uiTestReducesMotion = false }
        TypingIndicatorMotion.uiTestReducesMotion = false
        XCTAssertFalse(TypingIndicatorMotion.isReduced(system: false))
        XCTAssertTrue(TypingIndicatorMotion.isReduced(system: true))
        TypingIndicatorMotion.uiTestReducesMotion = true
        XCTAssertTrue(TypingIndicatorMotion.isReduced(system: false), "the UI-test override did not reduce motion")
    }
}
