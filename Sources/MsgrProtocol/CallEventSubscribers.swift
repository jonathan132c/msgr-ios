import Foundation

/// The coordinator's live event subscriptions (MSGR-371), shared with every stream's termination handler so a
/// consumer going away unsubscribes SYNCHRONOUSLY and holds nothing that keeps the coordinator alive.
///
/// The handler used to be `Task { [weak self] in await self?.unsubscribe(id) }`: the task promotes `self` to a
/// strong reference for the actor hop, so under load it could start before the coordinator's owner let go and
/// become its LAST owner — releasing the coordinator, and the database its signaling holds, on a cooperative
/// thread later (the SIGSEGV against SQLCipher's exit-time shutdown that `CallCoordinatorOwnershipTests` pins;
/// measured 253 of 20,000 releases deferred under CPU contention). Continuations are yielded and finished only
/// OUTSIDE the lock: `finish()` runs the termination handler synchronously, and the handler takes the lock.
/// `@unchecked Sendable`: its only mutable state, `continuations`, is read and written only under `lock`.
final class CallEventSubscribers: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<CallEvent>.Continuation]

    init(_ observers: [AsyncStream<CallEvent>.Continuation]) {
        continuations = Dictionary(uniqueKeysWithValues: observers.map { (UUID(), $0) })
    }

    func add(_ id: UUID, _ continuation: AsyncStream<CallEvent>.Continuation) {
        lock.withLock { continuations[id] = continuation }
    }

    func remove(_ id: UUID) {
        lock.withLock { continuations[id] = nil }
    }

    /// A snapshot to yield to, taken under the lock and used outside it.
    var current: [AsyncStream<CallEvent>.Continuation] {
        lock.withLock { Array(continuations.values) }
    }

    /// Empties the set and returns what it held, for the caller to finish outside the lock.
    func removeAll() -> [AsyncStream<CallEvent>.Continuation] {
        lock.withLock {
            defer { continuations.removeAll() }
            return Array(continuations.values)
        }
    }
}
