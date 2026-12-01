import Foundation

/// MSGR-4.31-IOS: `RecordingMessaging`'s in-flight boundary for `sendText`. While held, every send that `pass`es stays
/// suspended, in arrival order, until the test releases it — as a success or as a throw — never on elapsed time.
/// Otherwise a send passes at once.
final class SendTextGate: @unchecked Sendable {
    private let lock = NSLock()
    private var holding = false
    private var held: [CheckedContinuation<Bool, Never>] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func hold() {
        lock.withLock { holding = true }
    }

    /// How many sends are suspended right now.
    var heldCount: Int {
        lock.withLock { held.count }
    }

    /// Returns once at least `count` sends are suspended here.
    func waitUntilHeld(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                guard held.count < count else { return true }
                waiters.append((count, continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Lets the OLDEST held send return; `failing` makes it throw. False when nothing was held.
    @discardableResult
    func releaseOldest(failing: Bool = false) -> Bool {
        let first = lock.withLock { held.isEmpty ? nil : held.removeFirst() }
        first?.resume(returning: failing)
        return first != nil
    }

    /// Lets every held send return successfully and stops holding later ones.
    func releaseAll() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            defer {
                holding = false
                held.removeAll()
            }
            return held
        }
        waiting.forEach { $0.resume(returning: false) }
    }

    /// Suspends while holding; answers whether the release asked this send to throw.
    func pass() async -> Bool {
        guard lock.withLock({ holding }) else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>]? in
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
            ready.forEach { $0.resume() }
        }
    }
}
