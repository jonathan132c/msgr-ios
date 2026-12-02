import Foundation
import XCTest

/// MSGR-4.31-IOS: `RecordingMessaging`'s in-flight boundary for `sendText`. While held, every send that `pass`es stays
/// suspended, in arrival order, until the test releases it — as a success or as a throw — never on elapsed time.
/// Otherwise a send passes at once. Waiting for held sends is bounded: a send that never arrives fails the test.
final class SendTextGate: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let count: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let lock = NSLock()
    private var holding = false
    private var held: [CheckedContinuation<Bool, Never>] = []
    private var waiters: [Waiter] = []

    func hold() {
        lock.withLock { holding = true }
    }

    /// How many sends are suspended right now.
    var heldCount: Int {
        lock.withLock { held.count }
    }

    /// Returns once at least `count` sends are suspended here, or fails the test after `timeout` seconds.
    func waitUntilHeld(
        _ count: Int,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let id = UUID()
        let reached = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let ready = lock.withLock { () -> Bool in
                guard held.count < count else { return true }
                waiters.append(Waiter(id: id, count: count, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume(returning: true)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.expire(id)
            }
        }
        if !reached {
            XCTFail("\(count) send(s) were never held within \(timeout) s", file: file, line: line)
        }
    }

    /// Lets the OLDEST held send return; `failing` makes it throw. False when nothing was held.
    @discardableResult
    func releaseOldest(failing: Bool = false) -> Bool {
        let first = lock.withLock { held.isEmpty ? nil : held.removeFirst() }
        first?.resume(returning: failing)
        return first != nil
    }

    /// Lets every held send return successfully, stops holding later ones and ends every pending wait unmet.
    func releaseAll() {
        let (sends, pending) = lock.withLock { () -> ([CheckedContinuation<Bool, Never>], [Waiter]) in
            defer {
                holding = false
                held.removeAll()
                waiters.removeAll()
            }
            return (held, waiters)
        }
        sends.forEach { $0.resume(returning: false) }
        pending.forEach { $0.continuation.resume(returning: false) }
    }

    /// Suspends while holding; answers whether the release asked this send to throw.
    func pass() async -> Bool {
        guard lock.withLock({ holding }) else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let ready = lock.withLock { () -> [CheckedContinuation<Bool, Never>]? in
                guard holding else { return nil }
                held.append(continuation)
                let count = held.count
                let ready = waiters.filter { $0.count <= count }.map(\.continuation)
                waiters.removeAll { $0.count <= count }
                return ready
            }
            guard let ready else {
                continuation.resume(returning: false)
                return
            }
            ready.forEach { $0.resume(returning: true) }
        }
    }

    /// The wait `id` timed out: ends it unmet, unless a held send already ended it.
    private func expire(_ id: UUID) {
        let waiter = lock.withLock { () -> Waiter? in
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: index)
        }
        waiter?.continuation.resume(returning: false)
    }
}
