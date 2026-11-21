import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-11.169-IOS (review nit 1 of MSGR-9.7-IOS): `BackgroundAttachmentTransport.run` waits through
/// `TransferWaiters`. A cancel that lands before the continuation is registered (the handler runs at once for an
/// already-cancelled task) or while the transfer runs must still end the wait — the delegate's completion is not
/// guaranteed for a task cancelled before it resumed — or Turn off's `BackupRunGate.stop()` would wait forever.
///
/// The fake task here never reports a completion after a cancel: the worst case. Pre-fix red (recorded in the lane
/// journal): with the old order (register, resume, `onCancel` only cancels the task) both cancel cases timed out.
final class BackgroundTransferCancelRaceTests: XCTestCase {
    /// A URLSession task stand-in that counts resumes and cancels and never calls back on its own.
    private final class SilentTask: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = 0
        private var cancelled = 0
        let started: XCTestExpectation?

        init(started: XCTestExpectation? = nil) {
            self.started = started
        }

        var resumes: Int {
            lock.withLock { resumed }
        }

        var cancels: Int {
            lock.withLock { cancelled }
        }

        func resume() {
            lock.withLock { resumed += 1 }
            started?.fulfill()
        }

        func cancel() {
            lock.withLock { cancelled += 1 }
        }
    }

    /// Holds the wait's outcome once it ended.
    private final class Ended: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TransferWaiters.Outcome?
        let done: XCTestExpectation

        init(done: XCTestExpectation) {
            self.done = done
        }

        var outcome: TransferWaiters.Outcome? {
            lock.withLock { value }
        }

        func record(_ outcome: TransferWaiters.Outcome) {
            lock.withLock { value = outcome }
            done.fulfill()
        }
    }

    func testACancelBeforeTheContinuationIsRegisteredEndsTheWaitWithoutStartingTheTransfer() async {
        let waiters = TransferWaiters()
        let task = SilentTask()
        let ended = Ended(done: expectation(description: "the wait ended"))
        Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await ended.record(waiters.wait(id: 1, start: { task.resume() }, cancel: { task.cancel() }))
        }

        await fulfillment(of: [ended.done], timeout: 10)

        XCTAssertEqual(ended.outcome, .failure(.transport(URLError(.cancelled))))
        XCTAssertEqual(task.resumes, 0, "a cancelled transfer was started")
        XCTAssertEqual(task.cancels, 1)
        XCTAssertFalse(waiters.complete(1, with: .success(nil)), "a continuation stayed registered")
    }

    func testACancelWhileTheTransferRunsEndsTheWaitEvenIfTheTaskNeverReports() async {
        // The pre-fix order relied on the delegate's completion to resume the wait.
        let waiters = TransferWaiters()
        let started = expectation(description: "the transfer started")
        let task = SilentTask(started: started)
        let ended = Ended(done: expectation(description: "the wait ended"))
        let run = Task {
            await ended.record(waiters.wait(id: 2, start: { task.resume() }, cancel: { task.cancel() }))
        }
        await fulfillment(of: [started], timeout: 10)

        run.cancel()
        await fulfillment(of: [ended.done], timeout: 10)

        // The transport-cancel boundary: never a server answer (`.http`) or any other failure.
        XCTAssertEqual(ended.outcome, .failure(.transport(URLError(.cancelled))))
        XCTAssertEqual(task.cancels, 1, "the running URLSession task was not cancelled")
        XCTAssertFalse(waiters.complete(2, with: .success(nil)), "a late delegate completion resumed the wait again")
    }

    func testTheDelegateCompletionEndsAnUncancelledWaitExactlyOnce() async {
        let waiters = TransferWaiters()
        let started = expectation(description: "the transfer started")
        let task = SilentTask(started: started)
        let ended = Ended(done: expectation(description: "the wait ended"))
        let run = Task {
            await ended.record(waiters.wait(id: 3, start: { task.resume() }, cancel: { task.cancel() }))
        }
        await fulfillment(of: [started], timeout: 10)

        let served: TransferWaiters.Outcome = .failure(.http(status: 503, body: Data()))
        XCTAssertTrue(waiters.complete(3, with: served))
        await fulfillment(of: [ended.done], timeout: 10)
        await run.value

        XCTAssertEqual(ended.outcome, served, "a server failure must reach the caller unchanged")
        XCTAssertFalse(waiters.complete(3, with: .success(nil)))
        XCTAssertEqual(task.cancels, 0)
    }
}
