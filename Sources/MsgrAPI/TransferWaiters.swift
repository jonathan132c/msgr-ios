import Foundation

/// The continuations `BackgroundAttachmentTransport` parks each transfer on, keyed by its URLSession task identifier
/// (MSGR-11.169-IOS). Plain Swift so `swift test` pins the cancel race the iOS-only transport depends on.
///
/// Invariant: every `wait` ends exactly once — with the delegate's outcome (`complete`), or with `cancelled` as soon
/// as the awaiting task is cancelled. A cancel may land before the continuation is registered (`onCancel` runs at
/// once for an already-cancelled task) or while the transfer runs, and the delegate's completion is not guaranteed
/// for a task cancelled before it resumed, so the cancel side never relies on it: otherwise Turn off's
/// `BackupRunGate.stop()` could wait forever. A late completion after a cancel finds no waiter (`complete` is false).
///
/// `@unchecked Sendable` because the lock guards every mutable slot. Nothing here logs.
final class TransferWaiters: @unchecked Sendable {
    typealias Outcome = Result<URL?, MsgrAPIError>

    /// The outcome of a cancelled wait: the transport-cancel boundary, never a server answer.
    static let cancelled: Outcome = .failure(.transport(URLError(.cancelled)))

    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Outcome, Never>] = [:]
    private var cancelledIDs: Set<Int> = []

    init() {}

    /// Registers the wait for `id`, then calls `start` (the task's `resume()`), unless the caller was already
    /// cancelled: then `start` is never called. A cancel calls `cancel` (the task's `cancel()`) and ends the wait.
    func wait(id: Int, start: () -> Void, cancel: @escaping @Sendable () -> Void) async -> Outcome {
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let cancelledFirst: Bool = lock.withLock {
                    guard cancelledIDs.remove(id) == nil else { return true }
                    waiting[id] = continuation
                    return false
                }
                if cancelledFirst {
                    continuation.resume(returning: Self.cancelled)
                } else {
                    start()
                }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Outcome, Never>? = lock.withLock {
                guard let continuation = waiting.removeValue(forKey: id) else {
                    cancelledIDs.insert(id)
                    return nil
                }
                return continuation
            }
            cancel()
            continuation?.resume(returning: Self.cancelled)
        }
        // A cancel that raced the completion leaves its marker behind; drop it.
        lock.withLock { _ = cancelledIDs.remove(id) }
        return outcome
    }

    /// Ends `id`'s wait with the delegate's `outcome`; false when nothing waits (a relaunch, or a cancelled wait).
    @discardableResult
    func complete(_ id: Int, with outcome: Outcome) -> Bool {
        guard let continuation = lock.withLock({ waiting.removeValue(forKey: id) }) else { return false }
        continuation.resume(returning: outcome)
        return true
    }
}
