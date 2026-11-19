import Foundation
@testable import MsgrConversationFeature
import XCTest

/// MSGR-11.152-IOS: rendered phase continuity through the production typing → receive transaction, plus the
/// unchanged fade, reduced motion and removal rules. All asynchronous assertions await an observed frame, layout,
/// model change or parked/cancelled sleeper, bounded to five seconds. No wall-time sleeps or skips.
@MainActor
final class TypingIndicatorContinuityTests: XCTestCase {
    private var host: TypingIndicatorContinuityTestHost?
    private let accuracy = 1e-6

    override func setUp() async throws {
        // The hosted runner may have Reduce Motion on; pin the system value so only the tests' override decides.
        TypingIndicatorMotion.testSystemReducesMotion = false
        TypingIndicatorMotion.uiTestReducesMotion = false
        let host = try TypingIndicatorContinuityTestHost()
        self.host = host
        host.model.start()
        await waitUntil("the production conversation has its baseline snapshot", timeout: 5) {
            host.model.phase == .ready && !host.model.rows.isEmpty
        }
        host.flushLayout()
        await waitUntil("the AppKit host delivers the initial notices layout", timeout: 5) {
            host.signals.noticeMeasurement?.date == host.clock.now && host.signals.noticeSize.height > 0
        }
    }

    override func tearDown() async throws {
        host?.close()
        host = nil
        TypingIndicatorMotion.uiTestReducesMotion = false
        TypingIndicatorMotion.testSystemReducesMotion = nil
    }

    private func rendered(
        _ description: String,
        _ predicate: @escaping @MainActor (TypingIndicatorFrame) -> Bool
    ) async throws -> TypingIndicatorFrame {
        let host = try XCTUnwrap(host)
        // Model observation and AppKit display are separate signals. Drive the pending display after the model
        // changed, then await the actual measured frame; an invalidated offscreen host need not draw itself.
        host.flushLayout()
        await waitUntil(description, timeout: 5) {
            host.signals.frames.count == 1 && host.signals.framesInMeasuredLayout.contains { predicate($0) }
        }
        XCTAssertEqual(host.signals.frames.count, 1, "the notices must render exactly one typing row")
        return try XCTUnwrap(host.signals.framesInMeasuredLayout.first { predicate($0) }, description)
    }

    private func startTyping() async throws -> TypingIndicatorFrame {
        let host = try XCTUnwrap(host)
        try host.typing(true)
        await waitUntil("typing reaches the real model", timeout: 5) { host.model.typingText != nil }
        let frame = try await rendered("the live row completes layout") {
            $0.fadeStart == nil && $0.date == host.clock.now && $0.size.height > 0
        }
        XCTAssertEqual(host.model.typingText, "Mara is typing")
        return frame
    }

    private func receive() async throws -> TypingIndicatorFrame {
        let host = try XCTUnwrap(host)
        let count = host.model.rows.count
        try host.receive()
        await waitUntil("the receive transaction clears typing and publishes its fade", timeout: 5) {
            host.model.rows.count == count + 1 && host.model.typingText == nil && host.model.typingFade != nil
        }
        return try await rendered("the first fade frame is delivered at the unchanged clock date") {
            $0.fadeStart == host.clock.now && $0.date == host.clock.now
        }
    }

    private func parked(_ duration: Duration, count: Int = 1) async throws {
        let host = try XCTUnwrap(host)
        let signal = expectation(description: "the production sleeper parks \(duration), count \(count)")
        host.sleeper.fulfill(signal, whenParked: duration, count: count)
        await fulfillment(of: [signal], timeout: 5)
    }

    private func rowRemoved(_ description: String) async throws {
        let host = try XCTUnwrap(host)
        await waitUntil("the model removes its typing state", timeout: 5) {
            host.model.typingText == nil && host.model.typingFade == nil
        }
        host.flushLayout()
        await waitUntil(description, timeout: 5) {
            guard let measurement = host.signals.noticeMeasurement else { return false }
            return measurement.date == host.clock.now && !measurement.hasTyping
                && host.model.typingText == nil && host.model.typingFade == nil
                && host.signals.frames.isEmpty && abs(host.signals.noticeSize.height - 2) < 0.01
        }
        XCTAssertFalse(ConversationListSlot.typing.isPresent(in: host.model))
    }

    private func assertPhases(_ frame: TypingIndicatorFrame, elapsed: TimeInterval) throws {
        XCTAssertEqual(frame.date.timeIntervalSince(frame.origin), elapsed, accuracy: accuracy)
        XCTAssertEqual(
            try XCTUnwrap(frame.shimmerOffset),
            TypingIndicatorAnimation.shimmerOffset(at: elapsed),
            accuracy: accuracy,
            "continuity shimmer phase must use total elapsed time"
        )
        XCTAssertEqual(frame.dots.count, 3)
        for (index, pose) in frame.dots.enumerated() {
            let expected = TypingIndicatorAnimation.dotPhase(dot: index + 1, at: elapsed)
            XCTAssertEqual(pose.rise, expected.rise, accuracy: accuracy, "continuity dot rise \(index + 1)")
            XCTAssertEqual(pose.opacity, expected.opacity, accuracy: accuracy, "continuity dot opacity \(index + 1)")
        }
    }

    func testReceivePreservesOriginAndAdvancesPhases() async throws {
        let host = try XCTUnwrap(host)
        let initial = try await startTyping()
        try assertPhases(initial, elapsed: 0)
        host.advance(seconds: 0.42)
        let live = try await rendered("the last live frame reaches 420 ms") {
            $0.fadeStart == nil && $0.date == host.clock.now
        }
        XCTAssertEqual(live.origin, initial.origin, "the live row must retain its initial animation origin")
        try assertPhases(live, elapsed: 0.42)
        let fade = try await receive()
        XCTAssertEqual(fade.origin, live.origin, "continuity origin must survive live-to-fading identity")
        XCTAssertEqual(fade.shimmerOffset, live.shimmerOffset, "continuity shimmer jumps at the branch transition")
        XCTAssertEqual(fade.dots, live.dots, "continuity dots jump at the branch transition")
        XCTAssertNotEqual(fade.origin, fade.fadeStart, "animation origin must not be the fade start")
        try assertPhases(fade, elapsed: 0.42)

        var frames = [initial, live, fade]
        for (advance, elapsed) in [(0.07, 0.49), (0.069, 0.559)] {
            host.advance(seconds: advance)
            let next = try await rendered("the fade delivers its frame at total elapsed \(elapsed)") {
                $0.fadeStart != nil && $0.date == host.clock.now
            }
            XCTAssertEqual(next.origin, live.origin, "continuity origin changed during the fade")
            XCTAssertNotEqual(next.shimmerOffset, frames.last?.shimmerOffset)
            XCTAssertNotEqual(next.dots, frames.last?.dots)
            for (index, poses) in zip(frames[frames.count - 1].dots, next.dots).enumerated() {
                XCTAssertNotEqual(poses.0, poses.1, "continuity dot \(index + 1) must advance during the fade")
            }
            try assertPhases(next, elapsed: elapsed)
            frames.append(next)
        }
        try host.trace("continuity-frame-trace", frames: frames)
    }

    func testFadeRetains140MillisecondEaseInOpacityAndOffset() async throws {
        let host = try XCTUnwrap(host)
        _ = try await startTyping()
        host.advance(seconds: 0.42)
        let first = try await receive()
        let fade = try XCTUnwrap(host.model.typingFade)
        let id = try XCTUnwrap(host.model.rows.last?.id)
        let entrance = try XCTUnwrap(host.model.rowEntrances[id])
        XCTAssertEqual(MessageMotion.typingFadeDuration, 0.14)
        XCTAssertEqual(MessageMotion.typingFadeCurve, CubicBezier(0.42, 0, 1, 1))
        XCTAssertEqual(fade.end.timeIntervalSince(fade.start), 0.14, accuracy: accuracy)
        XCTAssertEqual(entrance.start, fade.end, "the receive bubble must wait for the typing fade")
        XCTAssertEqual(first.fade, TypingFadePose(opacity: 1, offsetY: 0))
        XCTAssertFalse(first.timelinePaused)
        host.advance(seconds: 0.07)
        let middle = try await rendered("the fade reaches its ease-in midpoint") { $0.date == host.clock.now }
        // CSS ease-in at x=0.5 is 0.3153568126, independently sampled from the Bézier controls.
        XCTAssertEqual(middle.fade.opacity, 0.6846431874, accuracy: accuracy)
        // The six-point offset scales the same Date rounding error as opacity; scale its tolerance too.
        XCTAssertEqual(middle.fade.offsetY, -6 * 0.3153568126, accuracy: 6 * accuracy)
        let bubble = MessageMotion.pose(
            .receive,
            elapsed: host.clock.now.timeIntervalSince(entrance.start),
            reduced: false
        )
        XCTAssertEqual(bubble.rowHeight, 0, "the bubble opened before the fade ended")
        // Sample 1 ms past the endpoint so Date rounding cannot leave a residual fade pose.
        host.advance(seconds: fade.end.timeIntervalSince(host.clock.now) + 0.001)
        let final = try await rendered("the fade reaches its final pose before cleanup is released") {
            $0.date == host.clock.now
        }
        XCTAssertEqual(final.fade, TypingFadePose(opacity: 0, offsetY: -6))
        try host.trace("fade-pose-trace", frames: [first, middle, final])
    }

    func testReducedMotionKeepsIndicatorStillWhileFadeAdvances() async throws {
        let host = try XCTUnwrap(host)
        TypingIndicatorMotion.uiTestReducesMotion = true
        let live = try await startTyping()
        XCTAssertTrue(live.timelinePaused)
        host.advance(seconds: 0.42)
        let laterLive = try await rendered("the reduced live row stays still at 420 ms") {
            $0.fadeStart == nil && $0.date == host.clock.now
        }
        XCTAssertTrue(laterLive.timelinePaused)
        XCTAssertEqual(laterLive.fade, live.fade)
        let first = try await receive()
        let end = try XCTUnwrap(host.model.typingFade?.end)
        host.advance(seconds: 0.07)
        let middle = try await rendered("the reduced opacity fade continues on its timeline") {
            $0.fadeStart != nil && $0.date == host.clock.now
        }
        // As in the full-motion test, cross the endpoint despite Date's fractional-second rounding.
        host.advance(seconds: end.timeIntervalSince(host.clock.now) + 0.001)
        let final = try await rendered("the reduced opacity fade completes") { $0.date == host.clock.now }
        for frame in [live, laterLive, first, middle, final] {
            XCTAssertNil(frame.shimmerOffset, "Reduce Motion must use plain text")
            XCTAssertEqual(frame.dots, Array(repeating: TypingDotPhase(rise: 0, opacity: 0.8), count: 3))
            XCTAssertEqual(frame.fade.offsetY, 0)
            XCTAssertEqual(frame.origin, live.origin)
        }
        XCTAssertFalse(first.timelinePaused, "pausing the reduced fade freezes its opacity")
        XCTAssertFalse(middle.timelinePaused)
        XCTAssertEqual(first.fade.opacity, 1)
        XCTAssertEqual(middle.fade.opacity, 0.6846431874, accuracy: accuracy)
        XCTAssertEqual(final.fade.opacity, 0, accuracy: accuracy)
        try host.trace("reduced-motion-frame-trace", frames: [live, laterLive, first, middle, final])
    }
}

extension TypingIndicatorContinuityTests {
    func testExpiryRemovesRowWithoutFade() async throws {
        let host = try XCTUnwrap(host)
        let live = try await startTyping()
        try await parked(.seconds(15))
        host.advance(seconds: 15)
        host.sleeper.release(.seconds(15))
        try await rowRemoved("the expiry removes the hosted row and its layout slot without a fade")
        XCTAssertNil(host.model.typingFade)
        try host.trace("expiry-lifecycle-trace", frames: [live], heights: [host.signals.noticeSize.height])
    }

    func testExplicitStopRemovesRowWithoutAdvancingClock() async throws {
        let host = try XCTUnwrap(host)
        let live = try await startTyping()
        try await parked(.seconds(15))
        let cancelled = expectation(description: "a peer stop cancels the typing expiry")
        host.sleeper.fulfill(cancelled, whenCancelled: .seconds(15))
        try host.typing(false)
        try await rowRemoved("the peer stop immediately removes the hosted row")
        await fulfillment(of: [cancelled], timeout: 5)
        XCTAssertEqual(host.clock.now, live.date, "stop must not depend on elapsed time")
        try host.trace("stop-lifecycle-trace", frames: [live], heights: [host.signals.noticeSize.height])
    }

    func testTypingRefreshPreservesOrigin() async throws {
        let host = try XCTUnwrap(host)
        let first = try await startTyping()
        try await parked(.seconds(15))
        host.advance(seconds: 0.42)
        let refreshedDuration = host.refreshedExpiryDuration
        try host.typing(true)
        try await parked(refreshedDuration, count: refreshedDuration == .seconds(15) ? 2 : 1)
        let refreshed = try await rendered("the refreshed live row retains its elapsed phase") {
            $0.date == host.clock.now && $0.fadeStart == nil
        }
        XCTAssertEqual(refreshed.origin, first.origin)
        try assertPhases(refreshed, elapsed: 0.42)
        XCTAssertNil(host.model.typingFade)
    }

    func testFadeCompletionRemovesRowAndNextSessionGetsFreshOrigin() async throws {
        let host = try XCTUnwrap(host)
        let live = try await startTyping()
        host.advance(seconds: 0.42)
        _ = try await receive()
        let end = try XCTUnwrap(host.model.typingFade?.end)
        let duration = Duration.milliseconds(Int64((end.timeIntervalSince(host.clock.now) * 1000).rounded(.up)))
        try await parked(duration)
        host.advance(seconds: 0.141)
        host.sleeper.release(duration)
        try await rowRemoved("the production settle removes the completed fade and its layout slot")
        let next = try await startTyping()
        XCTAssertEqual(next.origin, host.clock.now)
        XCTAssertNotEqual(next.origin, live.origin, "a later typing session inherited the removed row's origin")
        try assertPhases(next, elapsed: 0)
    }

    func testNewTypingCancelsFadeWithExistingLiveSemantics() async throws {
        let host = try XCTUnwrap(host)
        let live = try await startTyping()
        host.advance(seconds: 0.42)
        _ = try await receive()
        host.advance(seconds: 0.07)
        try host.typing(true)
        await waitUntil("renewed typing cancels the fade in the real model", timeout: 5) {
            host.model.typingText != nil && host.model.typingFade == nil
        }
        let renewed = try await rendered("renewed typing restores the live row's effects") {
            $0.fadeStart == nil && $0.date == host.clock.now
        }
        XCTAssertEqual(renewed.fade, TypingFadePose(opacity: 1, offsetY: 0))
        XCTAssertFalse(renewed.timelinePaused)
        XCTAssertEqual(renewed.origin, live.origin)
        try assertPhases(renewed, elapsed: 0.49)
    }

    func testFadePreservesMeasuredRowHeightAndGap() async throws {
        let host = try XCTUnwrap(host)
        let live = try await startTyping()
        let expectedHeight = live.size.height + ConversationStyle.messageSpacing + 2
        await waitUntil("the live row's measured height includes its actual notice gap", timeout: 5) {
            abs(host.signals.noticeSize.height - expectedHeight) < 0.01
        }
        let liveHeight = host.signals.noticeSize.height
        host.advance(seconds: 0.42)
        let first = try await receive()
        let firstHeight = host.signals.noticeSize.height
        host.advance(seconds: 0.07)
        let middle = try await rendered("the measured fading row reaches its midpoint") {
            $0.date == host.clock.now && $0.fadeStart != nil
        }
        let middleHeight = host.signals.noticeSize.height
        XCTAssertEqual(first.size.height, live.size.height, accuracy: 0.01)
        XCTAssertEqual(middle.size.height, live.size.height, accuracy: 0.01)
        XCTAssertEqual(firstHeight, liveHeight, accuracy: 0.01)
        XCTAssertEqual(middleHeight, liveHeight, accuracy: 0.01)
        XCTAssertEqual(ConversationListSlot.typing.gap(in: host.model), ConversationStyle.messageSpacing)
        let end = try XCTUnwrap(host.model.typingFade?.end)
        // The sleeper was scheduled at the fade start; releasing that exact original duration drives real cleanup.
        let duration = Duration.milliseconds(Int64((end.timeIntervalSince(first.date) * 1000).rounded(.up)))
        try await parked(duration)
        host.advance(seconds: 0.071)
        host.sleeper.release(duration)
        try await rowRemoved("the completed fade releases the measured occupied slot")
        try host.trace(
            "measured-layout-trace",
            frames: [live, first, middle],
            heights: [liveHeight, firstHeight, middleHeight, host.signals.noticeSize.height]
        )
    }
}
