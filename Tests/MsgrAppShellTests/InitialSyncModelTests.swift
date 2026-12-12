import Foundation
@testable import MsgrAppShell
import MsgrProtocol
import XCTest

/// A sleeper the test fires by hand: each `sleep` parks until `fire()` (or its task is cancelled), so the re-request
/// timer's every branch runs without a real wait. `sleeps` records each requested delay, in order.
final class ManualSleeper: @unchecked Sendable {
    private struct Parked {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var parked: [Parked] = []
    private var delays: [Duration] = []
    private var cancelled = 0
    private var watchers: [(Int, XCTestExpectation)] = []

    var sleeps: [Duration] {
        lock.withLock { delays }
    }

    var cancellations: Int {
        lock.withLock { cancelled }
    }

    var pendingCount: Int {
        lock.withLock { parked.count }
    }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready = lock.withLock { () -> [XCTestExpectation] in
                    delays.append(duration)
                    parked.append(Parked(id: id, continuation: continuation))
                    let count = delays.count
                    let due = watchers.filter { $0.0 <= count }.map(\.1)
                    watchers.removeAll { $0.0 <= count } // each expectation is fulfilled exactly once
                    return due
                }
                ready.forEach { $0.fulfill() }
            }
        } onCancel: {
            let entry = lock.withLock { () -> Parked? in
                guard let index = parked.firstIndex(where: { $0.id == id }) else { return nil }
                cancelled += 1
                return parked.remove(at: index)
            }
            entry?.continuation.resume(throwing: CancellationError())
        }
    }

    /// An expectation fulfilled once `count` sleeps have been requested in total.
    func expectation(sleepsReaching count: Int, in test: XCTestCase) -> XCTestExpectation {
        let expectation = test.expectation(description: "\(count) sleeps requested")
        let done = lock.withLock { () -> Bool in
            if delays.count >= count {
                return true
            }
            watchers.append((count, expectation))
            return false
        }
        if done {
            expectation.fulfill()
        }
        return expectation
    }

    /// Ends the oldest parked sleep, as if its delay had elapsed.
    func fire() {
        let entry = lock.withLock { () -> Parked? in
            parked.isEmpty ? nil : parked.removeFirst()
        }
        entry?.continuation.resume()
    }
}

/// Counts requests the model sent and lets a test wait, bounded, for the n-th.
final class RequestProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var watchers: [(Int, XCTestExpectation)] = []

    var total: Int {
        lock.withLock { count }
    }

    func record() {
        let ready = lock.withLock { () -> [XCTestExpectation] in
            count += 1
            let due = watchers.filter { $0.0 <= count }.map(\.1)
            watchers.removeAll { $0.0 <= count }
            return due
        }
        ready.forEach { $0.fulfill() }
    }

    func expectation(reaching n: Int, in test: XCTestCase) -> XCTestExpectation {
        let expectation = test.expectation(description: "\(n) requests sent")
        let done = lock.withLock { () -> Bool in
            if count >= n {
                return true
            }
            watchers.append((n, expectation))
            return false
        }
        if done {
            expectation.fulfill()
        }
        return expectation
    }
}

/// A clock the test moves by hand, so the remaining delay after a stop / resume is exact.
final class ManualClock: @unchecked Sendable {
    static let origin = ContinuousClock.now

    private let lock = NSLock()
    private var offset: Duration = .zero

    var now: ContinuousClock.Instant {
        lock.withLock { Self.origin + offset }
    }

    func advance(by duration: Duration) {
        lock.withLock { offset += duration }
    }
}

/// MSGR-32.13-IOS AC2: the overlay's state machine and the re-request timer, driven through the model's injected
/// completion check, request, progress feed and sleeper. Timer expiry, an explicit stop and completion are separate.
@MainActor
final class InitialSyncModelTests: XCTestCase {
    private struct Rig {
        let model: InitialSyncModel
        let feed: InitialStateProgressFeed
        let sleeper: ManualSleeper
        let probe: RequestProbe
        let completed: CompletionLog
    }

    @MainActor
    final class CompletionLog {
        var count = 0
    }

    private func rig(
        alreadyComplete: Bool = false,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ManualClock.origin }
    ) -> Rig {
        let feed = InitialStateProgressFeed()
        let sleeper = ManualSleeper()
        let probe = RequestProbe()
        let log = CompletionLog()
        let model = InitialSyncModel(
            isComplete: { alreadyComplete },
            sendRequest: { probe.record() },
            updates: { feed.updates() },
            sleep: { try await sleeper.sleep($0) },
            now: now,
            onCompleted: { log.count += 1 }
        )
        return Rig(model: model, feed: feed, sleeper: sleeper, probe: probe, completed: log)
    }

    /// `resume()` and waits for its completion check, first request and armed timer.
    private func resumed(_ rig: Rig) async {
        rig.model.resume()
        await rig.model.pending?.value
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 1, in: self)], timeout: 10)
    }

    // MARK: - Request and visibility

    func testResumeRequestsAtOnceAndShowsTheOverlayWhileTheStoreHoldsNoMarker() async {
        let rig = rig()
        XCTAssertEqual(rig.model.state, .checking)
        XCTAssertFalse(rig.model.isSyncing, "the overlay shows before the store was even read")

        await resumed(rig)
        await fulfillment(of: [rig.probe.expectation(reaching: 1, in: self)], timeout: 10)

        XCTAssertEqual(rig.model.requestCount, 1)
        XCTAssertEqual(rig.model.state, .syncing(received: 0, total: 0))
        XCTAssertTrue(rig.model.isSyncing)
        XCTAssertEqual(rig.sleeper.sleeps, [.seconds(60)], "the stall timer is armed at 60 s")
    }

    func testAStoreThatAlreadyHoldsTheMarkerNeverShowsTheOverlayAndSendsNothing() async {
        let rig = rig(alreadyComplete: true)

        rig.model.resume()
        await rig.model.pending?.value

        XCTAssertEqual(rig.model.state, .complete)
        XCTAssertFalse(rig.model.isSyncing)
        XCTAssertEqual(rig.model.requestCount, 0)
        XCTAssertEqual(rig.probe.total, 0)
        XCTAssertTrue(rig.sleeper.sleeps.isEmpty, "no timer for a device that already imported")
        XCTAssertEqual(rig.completed.count, 1)
    }

    func testTheOverlayOnlyDismissesOnCompletionNotOnRequestChunksOrRejection() async {
        let rig = rig()
        await resumed(rig)
        XCTAssertTrue(rig.model.isSyncing, "dismissed by the request")

        rig.feed.publish(.receiving(received: 1, total: 3))
        await awaitLinkState("a chunk arrived") { rig.model.state == .syncing(received: 1, total: 3) }
        XCTAssertTrue(rig.model.isSyncing, "dismissed by a partial response")

        rig.feed.publish(.rejected)
        rig.feed.publish(.receiving(received: 2, total: 3))
        await awaitLinkState("the next chunk arrived") { rig.model.state == .syncing(received: 2, total: 3) }
        XCTAssertTrue(rig.model.isSyncing, "dismissed by a rejected response")

        rig.feed.publish(.completed)
        await awaitLinkState("completion") { rig.model.state == .complete }
        XCTAssertFalse(rig.model.isSyncing)
        XCTAssertEqual(rig.completed.count, 1, "privacy preferences are reloaded exactly once")
    }

    /// MSGR-11.255-IOS: a refused response applied nothing, so the "Received N of M parts" line it left behind goes
    /// back to the waiting line; the overlay stays and the timer, the unanswered count and the delay are untouched.
    func testARejectedResponseReturnsTheLineToWaitingAndKeepsTheOverlayAndTheTimer() async {
        let rig = rig()
        await resumed(rig)
        rig.feed.publish(.receiving(received: 2, total: 3))
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 2, in: self)], timeout: 10)
        XCTAssertEqual(InitialSyncPresenter.progress(rig.model.state), "Received 2 of 3 parts")
        let requests = rig.model.requestCount
        let sleeps = rig.sleeper.sleeps
        let cancellations = rig.sleeper.cancellations

        rig.feed.publish(.rejected)
        await awaitLinkState("the rejection cleared the stale line", timeout: 5) {
            rig.model.state == .syncing(received: 0, total: 0)
        }

        XCTAssertEqual(rig.model.state, .syncing(received: 0, total: 0), "the stale line stayed")
        XCTAssertEqual(InitialSyncPresenter.progress(rig.model.state), InitialSyncPresenter.waiting)
        XCTAssertTrue(rig.model.isSyncing, "a rejection dismissed the overlay")
        XCTAssertEqual(rig.model.requestCount, requests, "a rejection sent a request")
        XCTAssertEqual(rig.sleeper.sleeps, sleeps, "a rejection re-armed the timer")
        XCTAssertEqual(rig.sleeper.cancellations, cancellations, "a rejection cancelled the timer")
        XCTAssertFalse(rig.model.isStalled)
        XCTAssertEqual(rig.completed.count, 0, "a rejection was treated as completion")
    }

    // MARK: - Timer expiry

    func testTimerExpiryRequestsAgainWithADoublingDelayCappedAtAnHourAndStopsAfterEightUnanswered() async {
        let rig = rig()
        await resumed(rig)

        for expiry in 1 ... 8 {
            rig.sleeper.fire()
            await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: expiry + 1, in: self)], timeout: 10)
            XCTAssertEqual(rig.model.requestCount, expiry + 1, "expiry \(expiry) did not re-request")
        }
        XCTAssertEqual(
            rig.sleeper.sleeps,
            [60, 120, 240, 480, 960, 1920, 3600, 3600, 3600].map { Duration.seconds($0) },
            "60 s, doubling, capped at 1 h"
        )

        let timer = rig.model.timer
        rig.sleeper.fire() // the ninth unanswered expiry gives up
        await timer?.value
        XCTAssertEqual(rig.sleeper.pendingCount, 0, "the timer kept running after giving up")
        XCTAssertEqual(rig.model.requestCount, 9, "more than 8 re-requests")
        XCTAssertTrue(rig.model.isSyncing, "giving up must not dismiss the overlay")
    }

    func testAChunkResetsTheUnansweredCountAndTheDelay() async {
        let rig = rig()
        await resumed(rig)
        rig.sleeper.fire()
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 2, in: self)], timeout: 10)
        XCTAssertEqual(rig.sleeper.sleeps.last, .seconds(120))

        rig.feed.publish(.receiving(received: 1, total: 4))
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 3, in: self)], timeout: 10)

        XCTAssertEqual(rig.sleeper.sleeps.last, .seconds(60), "a chunk did not start the delay over")
        XCTAssertEqual(rig.sleeper.cancellations, 1, "the superseded timer was not cancelled")
    }

    // MARK: - Explicit stop

    func testStopCancelsTheTimerAndASleepFiringLaterSendsNothing() async {
        let rig = rig()
        await resumed(rig)
        XCTAssertEqual(rig.model.requestCount, 1)

        rig.model.stop()
        XCTAssertEqual(rig.sleeper.cancellations, 1, "stop() left the timer sleeping")
        rig.sleeper.fire() // nothing is parked any more

        XCTAssertEqual(rig.model.requestCount, 1, "stop() sent a request")
        XCTAssertEqual(rig.sleeper.pendingCount, 0)
        XCTAssertTrue(rig.model.isSyncing, "stop() is not completion")
    }

    /// A foreground round trip is not a fresh cycle: the request already out is not re-sent, the timer is re-armed for
    /// what is left of the current delay, and the backoff is kept, so app switches cannot flood the phone.
    func testResumeAfterStopKeepsTheBackoffAndWaitsOutTheRemainingDelay() async {
        let clock = ManualClock()
        let rig = rig(now: { clock.now })
        await resumed(rig)
        rig.sleeper.fire() // first expiry: re-request, delay doubles to 120 s
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 2, in: self)], timeout: 10)
        XCTAssertEqual(rig.model.requestCount, 2)

        clock.advance(by: .seconds(45))
        rig.model.stop()
        rig.model.resume()
        await rig.model.pending?.value
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 3, in: self)], timeout: 10)

        XCTAssertEqual(rig.model.requestCount, 2, "resume re-sent the snapshot request")
        XCTAssertEqual(rig.sleeper.sleeps.last, .seconds(75), "the timer was not re-armed for the remaining delay")

        rig.sleeper.fire() // the remaining delay elapses: one unanswered expiry, and the backoff continues
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 4, in: self)], timeout: 10)
        XCTAssertEqual(rig.model.requestCount, 3)
        XCTAssertEqual(rig.sleeper.sleeps.last, .seconds(240), "the backoff was reset by the foreground")
    }

    // MARK: - Giving up and retry

    func testGivingUpShowsTheStalledStateAndRetryStartsAFreshCycle() async {
        let rig = rig()
        await resumed(rig)
        for expiry in 1 ... 8 {
            rig.sleeper.fire()
            await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: expiry + 1, in: self)], timeout: 10)
        }
        XCTAssertFalse(rig.model.isStalled)
        let timer = rig.model.timer
        rig.sleeper.fire() // the ninth unanswered expiry gives up
        await timer?.value
        XCTAssertTrue(rig.model.isStalled, "giving up left no failure state")
        XCTAssertTrue(rig.model.isSyncing, "giving up must not dismiss the overlay")

        rig.model.retry()
        await fulfillment(of: [rig.sleeper.expectation(sleepsReaching: 10, in: self)], timeout: 10)
        XCTAssertFalse(rig.model.isStalled)
        XCTAssertEqual(rig.model.requestCount, 10, "retry did not request again")
        XCTAssertEqual(rig.sleeper.sleeps.last, .seconds(60), "retry did not start the delay over")
    }

    func testRetryOutsideTheStalledStateDoesNothing() async {
        let rig = rig()
        await resumed(rig)
        rig.model.retry()
        XCTAssertEqual(rig.model.requestCount, 1)
        XCTAssertEqual(rig.sleeper.sleeps.count, 1)
    }

    // MARK: - Completion

    func testCompletionCancelsTheTimer() async {
        let rig = rig()
        await resumed(rig)

        rig.feed.publish(.completed)
        await awaitLinkState("completion") { rig.model.state == .complete }
        XCTAssertEqual(rig.sleeper.cancellations, 1, "completion left the timer sleeping")

        rig.sleeper.fire()
        XCTAssertEqual(rig.model.requestCount, 1, "a request went out after completion")
    }

    /// The feed is process-wide: a previous account's `.completed` must not dismiss a new account's overlay. A late
    /// subscriber learns of a finished import from the store's marker instead (checked after it subscribed).
    func testAStaleCompletionFromBeforeTheModelSubscribedDoesNotDismissTheOverlay() async {
        let rig = rig()
        rig.feed.publish(.completed)

        await resumed(rig)

        XCTAssertEqual(rig.model.state, .syncing(received: 0, total: 0))
        XCTAssertTrue(rig.model.isSyncing)
        XCTAssertEqual(rig.completed.count, 0)
    }
}
