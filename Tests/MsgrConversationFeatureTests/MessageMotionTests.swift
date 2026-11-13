@testable import MsgrConversationFeature
import XCTest

/// MSGR-21.2-IOS: the send / receive entrance as pure functions of time, against the artboard's keyframes
/// (design/msgr/MessageMotion.dc.html: `send-in`, `recv-in`, `row-grow`, `typing-out`, `fade-only`). These tests pin
/// elapsed motion time; simulator action and accessibility-snapshot latency cannot measure these durations.
final class MessageMotionTests: XCTestCase {
    private let accuracy = 1e-6

    // MARK: Constants

    func testTheDurationsAreTheArtboards() {
        XCTAssertEqual(MessageMotion.sendDuration, 0.380)
        XCTAssertEqual(MessageMotion.receiveDuration, 0.340)
        XCTAssertEqual(MessageMotion.rowGrowDuration, 0.280)
        XCTAssertEqual(MessageMotion.typingFadeDuration, 0.140)
        XCTAssertEqual(MessageMotion.reducedDuration, 0.150)
        XCTAssertEqual(MessageMotion.stagger, 0.070)
        XCTAssertEqual(MessageMotion.duration(.send, reduced: false), 0.380)
        XCTAssertEqual(MessageMotion.duration(.receive, reduced: false), 0.340)
        XCTAssertEqual(MessageMotion.duration(.send, reduced: true), 0.150)
        XCTAssertEqual(MessageMotion.duration(.receive, reduced: true), 0.150)
    }

    func testTheEasingsAreTheArtboardsCurves() {
        XCTAssertEqual(MessageMotion.sendCurve, CubicBezier(0.2, 0.9, 0.25, 1.12))
        XCTAssertEqual(MessageMotion.receiveCurve, CubicBezier(0.2, 0.9, 0.25, 1.1))
        XCTAssertEqual(MessageMotion.rowGrowCurve, CubicBezier(0.2, 0.8, 0.2, 1))
        // CSS `ease-in`.
        XCTAssertEqual(MessageMotion.typingFadeCurve, CubicBezier(0.42, 0, 1, 1))
        // `fade-only`: linear.
        XCTAssertEqual(MessageMotion.reducedCurve, CubicBezier(0, 0, 1, 1))
        XCTAssertEqual(MessageMotion.sendCrossFadeFraction, 0.55)
        XCTAssertEqual(MessageMotion.receiveFadeInFraction, 0.35)
    }

    func testTheCubicBezierSolverMatchesCSS() {
        // CSS `ease` (.25,.1,.25,1) at 50 % of the time is 80.24 % of the way (the browsers' own solver).
        XCTAssertEqual(CubicBezier(0.25, 0.1, 0.25, 1).value(at: 0.5), 0.8024034, accuracy: 1e-4)
        XCTAssertEqual(CubicBezier(0, 0, 1, 1).value(at: 0.3), 0.3, accuracy: 1e-6, "a linear curve is the identity")
        for curve in [MessageMotion.sendCurve, MessageMotion.receiveCurve, MessageMotion.rowGrowCurve] {
            XCTAssertEqual(curve.value(at: 0), 0, accuracy: accuracy)
            XCTAssertEqual(curve.value(at: 1), 1, accuracy: accuracy)
            XCTAssertEqual(curve.value(at: -1), 0, accuracy: accuracy, "progress is clamped below")
            XCTAssertEqual(curve.value(at: 2), 1, accuracy: accuracy, "progress is clamped above")
        }
    }

    // MARK: Send

    func testSendStartsAtTheComposerField() {
        let pose = MessageMotion.pose(.send, elapsed: 0, reduced: false)
        XCTAssertEqual(pose.offsetX, -56, accuracy: accuracy)
        XCTAssertEqual(pose.offsetY, 74, accuracy: accuracy)
        XCTAssertEqual(pose.scaleX, 0.90, accuracy: accuracy)
        XCTAssertEqual(pose.scaleY, 0.82, accuracy: accuracy)
        XCTAssertEqual(pose.opacity, 0.9, accuracy: accuracy)
        XCTAssertEqual(pose.fillProgress, 0, accuracy: accuracy, "the bubble starts in the field's fill and ink")
        XCTAssertEqual(pose.cornerProgress, 0, accuracy: accuracy, "the bubble starts at the field's 15 pt radius")
        XCTAssertEqual(pose.rowHeight, 0, accuracy: accuracy, "the row opens from 0")
    }

    func testSendHasCrossFadedToTheAccentBubbleBy55Percent() {
        let crossFade = MessageMotion.pose(.send, elapsed: 0.380 * 0.55, reduced: false)
        XCTAssertEqual(crossFade.fillProgress, 1, accuracy: accuracy)
        // CSS curve evaluated at x = .55: y = 1.020053002930067 (the transform's slight overshoot).
        XCTAssertEqual(crossFade.offsetX, 1.1229681641, accuracy: accuracy)
        XCTAssertEqual(crossFade.offsetY, -1.4839222168, accuracy: accuracy)
        XCTAssertEqual(crossFade.scaleX, 1.0020053003, accuracy: accuracy)
        XCTAssertEqual(crossFade.scaleY, 1.0036095405, accuracy: accuracy)
        XCTAssertEqual(crossFade.opacity, 1, accuracy: accuracy)
        XCTAssertEqual(crossFade.rowHeight, 0.9908060330, accuracy: accuracy)
        // The curve's fast start (and its overshoot, clamped as CSS clamps a colour) is near the accent early; 10 %
        // of the way it is still part-way.
        let before = MessageMotion.pose(.send, elapsed: 0.380 * 0.1, reduced: false)
        XCTAssertGreaterThan(before.fillProgress, 0)
        XCTAssertLessThan(before.fillProgress, 1, "the cross-fade is not a jump")
        XCTAssertNotEqual(crossFade.offsetY, 0, "the bubble is still moving at 55 %")
    }

    func testSendRestsAtItsPlaceAsTheAccentBubble() {
        let rest = MessageMotion.pose(.send, elapsed: 0.380, reduced: false)
        XCTAssertEqual(rest, .rest)
        XCTAssertEqual(MessageMotion.pose(.send, elapsed: 10, reduced: false), .rest, "it stays at rest")
    }

    func testSendOvershootsSlightly() {
        let samples = (0 ... 380).map { MessageMotion.pose(.send, elapsed: Double($0) / 1000, reduced: false) }
        let peak = samples.map(\.scaleX).max() ?? 0
        XCTAssertGreaterThan(peak, 1, "cubic-bezier(.2,.9,.25,1.12) overshoots")
        XCTAssertLessThan(peak, 1.03, "the overshoot is slight")
        XCTAssertTrue(samples.allSatisfy { $0.opacity <= 1 && $0.fillProgress <= 1 }, "an overshoot left 0 … 1")
    }

    // MARK: Receive

    func testReceiveStartsBelowAndTransparent() {
        let pose = MessageMotion.pose(.receive, elapsed: 0, reduced: false)
        XCTAssertEqual(pose.offsetX, 0, accuracy: accuracy)
        XCTAssertEqual(pose.offsetY, 96, accuracy: accuracy)
        XCTAssertEqual(pose.scaleX, 0.94, accuracy: accuracy)
        XCTAssertEqual(pose.scaleY, 0.94, accuracy: accuracy)
        XCTAssertEqual(pose.opacity, 0, accuracy: accuracy)
        XCTAssertEqual(pose.fillProgress, 1, accuracy: accuracy, "a received bubble has no colour motion")
        XCTAssertEqual(pose.cornerProgress, 1, accuracy: accuracy)
        XCTAssertEqual(pose.rowHeight, 0, accuracy: accuracy)
    }

    func testReceiveIsOpaqueBy35Percent() {
        let opaque = MessageMotion.pose(.receive, elapsed: 0.340 * 0.35, reduced: false)
        XCTAssertEqual(opaque.opacity, 1, accuracy: accuracy)
        XCTAssertEqual(opaque.offsetX, 0, accuracy: accuracy)
        XCTAssertEqual(opaque.offsetY, 6.8811848166, accuracy: accuracy)
        XCTAssertEqual(opaque.scaleX, 0.9956992595, accuracy: accuracy)
        XCTAssertEqual(opaque.scaleY, 0.9956992595, accuracy: accuracy)
        XCTAssertEqual(opaque.fillProgress, 1, accuracy: accuracy)
        XCTAssertEqual(opaque.rowHeight, 0.9163119114, accuracy: accuracy)
        let early = MessageMotion.pose(.receive, elapsed: 0.340 * 0.1, reduced: false).opacity
        XCTAssertGreaterThan(early, 0)
        XCTAssertLessThan(early, 1)
    }

    func testReceiveRestsAtItsPlace() {
        XCTAssertEqual(MessageMotion.pose(.receive, elapsed: 0.340, reduced: false), .rest)
        let samples = (0 ... 340).map { MessageMotion.pose(.receive, elapsed: Double($0) / 1000, reduced: false) }
        XCTAssertGreaterThan(samples.map(\.scaleX).max() ?? 0, 1, "the small spring of cubic-bezier(.2,.9,.25,1.1)")
    }

    // MARK: Make room

    func testTheRowGrowsFromZeroToItsHeightOver280Milliseconds() {
        XCTAssertEqual(MessageMotion.pose(.receive, elapsed: 0, reduced: false).rowHeight, 0, accuracy: accuracy)
        let middle = MessageMotion.pose(.receive, elapsed: 0.140, reduced: false).rowHeight
        XCTAssertEqual(middle, MessageMotion.rowGrowCurve.value(at: 0.5), accuracy: accuracy)
        XCTAssertGreaterThan(middle, 0.5, "cubic-bezier(.2,.8,.2,1) opens fast, then settles")
        XCTAssertEqual(MessageMotion.pose(.send, elapsed: 0.280, reduced: false).rowHeight, 1, accuracy: accuracy)
        let heights = (0 ... 280).map {
            MessageMotion.pose(.send, elapsed: Double($0) / 1000, reduced: false).rowHeight
        }
        XCTAssertTrue(zip(heights, heights.dropFirst()).allSatisfy { $0 <= $1 }, "the row shrank while opening")
    }

    // MARK: Before the start (a staggered or typing-delayed entrance)

    func testBeforeItsStartAnEntranceHoldsItsStartPose() {
        XCTAssertEqual(
            MessageMotion.pose(.receive, elapsed: -0.07, reduced: false),
            MessageMotion.pose(.receive, elapsed: 0, reduced: false)
        )
        XCTAssertEqual(
            MessageMotion.pose(.send, elapsed: -1, reduced: false),
            MessageMotion.pose(.send, elapsed: 0, reduced: false)
        )
    }

    // MARK: Typing fade

    func testTheTypingRowFadesOutUpwardOver140MillisecondsEaseIn() {
        let start = MessageMotion.typingFadePose(elapsed: 0, reduced: false)
        XCTAssertEqual(start.opacity, 1, accuracy: accuracy)
        XCTAssertEqual(start.offsetY, 0, accuracy: accuracy)
        let end = MessageMotion.typingFadePose(elapsed: 0.140, reduced: false)
        XCTAssertEqual(end.opacity, 0, accuracy: accuracy)
        XCTAssertEqual(end.offsetY, -6, accuracy: accuracy, "6 pt upward")
        let middle = MessageMotion.typingFadePose(elapsed: 0.070, reduced: false)
        XCTAssertGreaterThan(middle.opacity, 0.5, "ease-in starts slowly")
        let reduced = MessageMotion.typingFadePose(elapsed: 0.070, reduced: true)
        XCTAssertEqual(reduced.offsetY, 0, accuracy: accuracy, "Reduce Motion fades the typing row without moving it")
    }

    // MARK: Reduced motion

    func testReducedMotionIsAn150MillisecondOpacityFadeOnly() {
        for kind in [MessageMotion.Kind.send, .receive] {
            for time in [0, 0.03, 0.075, 0.12, 0.15, 0.2, 0.38] {
                let pose = MessageMotion.pose(kind, elapsed: time, reduced: true)
                XCTAssertEqual(pose.offsetX, 0, "\(kind) moved under Reduce Motion at \(time)")
                XCTAssertEqual(pose.offsetY, 0, "\(kind) moved under Reduce Motion at \(time)")
                XCTAssertEqual(pose.scaleX, 1, "\(kind) scaled under Reduce Motion at \(time)")
                XCTAssertEqual(pose.scaleY, 1, "\(kind) scaled under Reduce Motion at \(time)")
                XCTAssertEqual(pose.rowHeight, 1, "\(kind)'s row grew under Reduce Motion at \(time)")
                XCTAssertEqual(pose.fillProgress, 1, "\(kind)'s colour moved under Reduce Motion at \(time)")
                XCTAssertEqual(pose.cornerProgress, 1, "\(kind)'s shape moved under Reduce Motion at \(time)")
            }
            XCTAssertEqual(MessageMotion.pose(kind, elapsed: 0, reduced: true).opacity, 0, accuracy: accuracy)
            let middle = MessageMotion.pose(kind, elapsed: 0.015, reduced: true).opacity
            XCTAssertGreaterThan(middle, 0)
            XCTAssertLessThan(middle, 1)
            XCTAssertEqual(MessageMotion.pose(kind, elapsed: 0.150, reduced: true), .rest)
            assertReducedFadeLastsTheWhole150Milliseconds(kind)
        }
    }

    /// MSGR-11.155-IOS: the reduced fade lasts the whole 150 ms on its own monotonic curve, never the overshooting
    /// send / receive easing (which, clamped, is already fully opaque about 74 ms in).
    private func assertReducedFadeLastsTheWhole150Milliseconds(_ kind: MessageMotion.Kind) {
        let times = (Array(stride(from: 0, through: 150, by: 5)) + [100, 140]).sorted().map { Double($0) / 1000 }
        let opacities = times.map { MessageMotion.pose(kind, elapsed: $0, reduced: true).opacity }
        XCTAssertEqual(opacities.first ?? -1, 0, accuracy: accuracy, "\(kind) is not transparent at t=0")
        XCTAssertTrue(
            zip(opacities, opacities.dropFirst()).allSatisfy { $0 <= $1 },
            "\(kind)'s reduced fade is not monotonic"
        )
        for (time, opacity) in zip(times, opacities) {
            XCTAssertLessThanOrEqual(opacity, 1, "\(kind) exceeded opacity 1 at \(time)")
            if time < 0.150 {
                XCTAssertLessThan(opacity, 1, "\(kind)'s reduced fade finished early, at \(time)")
            }
        }
        let late = MessageMotion.pose(kind, elapsed: 0.140, reduced: true).opacity
        XCTAssertLessThan(late, 1, "\(kind) is fully opaque at 140 ms")
        XCTAssertLessThan(MessageMotion.pose(kind, elapsed: 0.100, reduced: true).opacity, 1)
        // The artboard's `fade-only` keyframes declare no easing of their own: a linear 0 -> 1 fade.
        XCTAssertEqual(MessageMotion.pose(kind, elapsed: 0.075, reduced: true).opacity, 0.5, accuracy: accuracy)
        XCTAssertEqual(late, 140.0 / 150.0, accuracy: accuracy)
        XCTAssertEqual(MessageMotion.pose(kind, elapsed: 0.150, reduced: true), .rest)
        XCTAssertEqual(MessageMotion.pose(kind, elapsed: 0.200, reduced: true), .rest)
    }

    @MainActor
    func testReducedMotionSharesTheTypingIndicatorsOverride() {
        defer { TypingIndicatorMotion.uiTestReducesMotion = false }
        TypingIndicatorMotion.uiTestReducesMotion = false
        XCTAssertFalse(MessageMotion.isReduced(system: false))
        XCTAssertTrue(MessageMotion.isReduced(system: true))
        TypingIndicatorMotion.uiTestReducesMotion = true
        XCTAssertTrue(MessageMotion.isReduced(system: false), "the -msgr-ui-test-reduce-motion override is not shared")
    }

    // MARK: Running window

    func testAnEntranceRunsOnlyUntilItsEnd() {
        let start = Date(timeIntervalSince1970: 1000)
        let entrance = MessageEntrance(kind: .send, start: start)
        XCTAssertTrue(entrance.isRunning(at: start, reduced: false))
        XCTAssertTrue(entrance.isRunning(at: start.addingTimeInterval(0.379), reduced: false))
        XCTAssertFalse(entrance.isRunning(at: start.addingTimeInterval(0.380), reduced: false))
        XCTAssertFalse(entrance.isRunning(at: start.addingTimeInterval(0.150), reduced: true))
        let delayed = MessageEntrance(kind: .receive, start: start.addingTimeInterval(0.14))
        XCTAssertTrue(delayed.isRunning(at: start, reduced: false), "a delayed entrance runs (at its start pose)")
        // `Date` keeps its seconds as a Double since 2001, so a sum is exact only to microseconds.
        XCTAssertEqual(delayed.end(reduced: false).timeIntervalSince(start), 0.48, accuracy: 1e-6)
    }

    func testSendAndReceiveSettleWithin500MillisecondsOnTheMotionClock() {
        let start = Date(timeIntervalSince1970: 1000)
        for kind in [MessageMotion.Kind.send, .receive] {
            let entrance = MessageEntrance(kind: kind, start: start)
            XCTAssertLessThanOrEqual(entrance.end(reduced: false).timeIntervalSince(start), 0.5)
            XCTAssertFalse(entrance.isRunning(at: start.addingTimeInterval(0.5), reduced: false))
            XCTAssertEqual(MessageMotion.pose(kind, elapsed: 0.5, reduced: false), .rest)
        }
    }

    func testTypingFadeThenReceiveSettleWithin500MillisecondsOnTheMotionClock() throws {
        let row = ConversationRow(
            id: "incoming", kind: .incoming, text: "After typing", caption: "14:02",
            quoteAuthor: nil, quoteText: nil, action: nil, isSafetyNumberChange: false
        )
        let plan = MessageMotion.plan(
            previous: [], rows: [row], isAtBottom: true, pendingSends: 0, typingCleared: true
        )
        let delay = try XCTUnwrap(plan.entrances.first?.delay)
        XCTAssertTrue(plan.fadesTyping)
        XCTAssertEqual(delay, 0.14, accuracy: accuracy)
        XCTAssertEqual(MessageMotion.typingFadePose(elapsed: delay, reduced: false).opacity, 0)
        XCTAssertEqual(MessageMotion.pose(.receive, elapsed: delay - delay, reduced: false).opacity, 0)
        XCTAssertLessThanOrEqual(delay + MessageMotion.receiveDuration, 0.5)
        XCTAssertEqual(MessageMotion.pose(.receive, elapsed: 0.5 - delay, reduced: false), .rest)
    }
}
