import Foundation
import MsgrCore
import XCTest

/// The typing schedule's edges: `started` at most every 10 s, `stopped` after 5 s idle or on send (only after a
/// `started`), an incoming `started` visible for 15 s.
final class TypingThrottleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    func testTheConstantsAreTheTicketsFigures() {
        XCTAssertEqual(TypingThrottle.startedInterval, 10)
        XCTAssertEqual(TypingThrottle.idleStop, 5)
        XCTAssertEqual(TypingThrottle.incomingDisplay, 15)
    }

    func testStartedIsSentAtMostEveryTenSecondsWhileTyping() {
        var throttle = TypingThrottle()
        XCTAssertEqual(throttle.composerChanged(at: at(0)), .started)
        XCTAssertNil(throttle.composerChanged(at: at(3)))
        XCTAssertNil(throttle.composerChanged(at: at(9.999)))
        XCTAssertEqual(throttle.composerChanged(at: at(10)), .started)
        XCTAssertNil(throttle.composerChanged(at: at(14)))
    }

    func testStoppedFollowsFiveSecondsOfIdleOnce() {
        var throttle = TypingThrottle()
        XCTAssertNil(throttle.tick(at: at(0)), "nothing outstanding")
        _ = throttle.composerChanged(at: at(0))
        _ = throttle.composerChanged(at: at(2))
        XCTAssertNil(throttle.tick(at: at(6.9)), "only 4.9 s since the last change")
        XCTAssertEqual(throttle.tick(at: at(7)), .stopped)
        XCTAssertNil(throttle.tick(at: at(20)), "stopped is sent once")
        XCTAssertEqual(throttle.composerChanged(at: at(21)), .started, "typing again restarts at once")
    }

    func testSendStopsOnlyAfterAStarted() {
        var throttle = TypingThrottle()
        XCTAssertNil(throttle.messageSent(at: at(0)))
        _ = throttle.composerChanged(at: at(1))
        XCTAssertEqual(throttle.messageSent(at: at(2)), .stopped)
        XCTAssertNil(throttle.tick(at: at(30)))
        XCTAssertEqual(throttle.composerChanged(at: at(3)), .started, "the next message's typing is not throttled")
    }

    func testAnIncomingStartedShowsForFifteenSeconds() {
        XCTAssertTrue(TypingThrottle.isIncomingVisible(since: at(0), now: at(0)))
        XCTAssertTrue(TypingThrottle.isIncomingVisible(since: at(0), now: at(14.999)))
        XCTAssertFalse(TypingThrottle.isIncomingVisible(since: at(0), now: at(15)))
        XCTAssertFalse(TypingThrottle.isIncomingVisible(since: at(10), now: at(0)), "a future start is not shown")
    }
}
