import Foundation
@testable import MsgrAppShell
import XCTest

/// A download pass that blocks until released, counting how many run at once. Waits are on its own signals.
final class GatedPass: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight = 0
    private var peak = 0
    private var started = 0
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var startWaiters: [(count: Int, expectation: XCTestExpectation)] = []

    var maxConcurrent: Int {
        lock.withLock { peak }
    }

    var passes: Int {
        lock.withLock { started }
    }

    /// Fulfils `expectation` once `count` passes have started (now or later).
    func fulfill(_ expectation: XCTestExpectation, whenStarted count: Int) {
        let already = lock.withLock {
            if started >= count {
                return true
            }
            startWaiters.append((count, expectation))
            return false
        }
        if already {
            expectation.fulfill()
        }
    }

    /// Lets every blocked pass finish.
    func releaseAll() {
        let blocked = lock.withLock {
            defer { gates.removeAll() }
            return gates
        }
        blocked.forEach { $0.resume() }
    }

    func run() async {
        await withCheckedContinuation { gate in
            let ready = lock.withLock {
                inFlight += 1
                started += 1
                peak = max(peak, inFlight)
                gates.append(gate)
                let ready = startWaiters.filter { $0.count <= started }.map(\.expectation)
                startWaiters.removeAll { $0.count <= started }
                return ready
            }
            ready.forEach { $0.fulfill() }
        }
        lock.withLock { inFlight -= 1 }
    }
}

/// MSGR-5.5-IOS: live delivery runs at most one attachment download pass at a time; requests that arrive while one
/// runs fold into exactly one more pass after it.
@MainActor
final class DownloadPassCoalescerTests: XCTestCase {
    func testABurstOfRequestsRunsOnePassAtATimeAndOneMoreAfter() async throws {
        let pass = GatedPass()
        let coalescer = DownloadPassCoalescer { await pass.run() }
        let first = expectation(description: "the first pass started")
        pass.fulfill(first, whenStarted: 1)

        coalescer.request()
        await fulfillment(of: [first], timeout: 5)
        for _ in 0 ..< 20 {
            coalescer.request()
        }
        XCTAssertEqual(pass.passes, 1, "a request started a second pass while one was running")

        let second = expectation(description: "the folded-in pass started")
        pass.fulfill(second, whenStarted: 2)
        pass.releaseAll()
        await fulfillment(of: [second], timeout: 5)
        pass.releaseAll()
        let loop = try XCTUnwrap(coalescer.running)
        await loop.value

        XCTAssertEqual(pass.passes, 2, "twenty requests during a pass are one more pass")
        XCTAssertEqual(pass.maxConcurrent, 1)
        XCTAssertNil(coalescer.running)
    }

    func testARequestAfterThePassEndedStartsANewOne() async {
        let pass = GatedPass()
        let coalescer = DownloadPassCoalescer { await pass.run() }
        let first = expectation(description: "the first pass started")
        pass.fulfill(first, whenStarted: 1)
        coalescer.request()
        await fulfillment(of: [first], timeout: 5)
        pass.releaseAll()
        await coalescer.running?.value
        XCTAssertNil(coalescer.running)

        let second = expectation(description: "a later request started a pass")
        pass.fulfill(second, whenStarted: 2)
        coalescer.request()
        await fulfillment(of: [second], timeout: 5)
        pass.releaseAll()
        await coalescer.running?.value

        XCTAssertEqual(pass.passes, 2)
        XCTAssertEqual(pass.maxConcurrent, 1)
    }
}
