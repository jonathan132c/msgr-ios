#if DEBUG
    import Foundation

    /// Thread-safe hand clock for timer unit/UI proofs. Cancelled registrations always resume, including a cancel
    /// racing registration. Advancing wakes sleepers directly; no polling and no wall-clock sleeps.
    final class InAppBannerTestClock: @unchecked Sendable {
        private struct Waiter {
            let deadline: Duration
            let continuation: CheckedContinuation<Void, any Error>
        }

        private let lock = NSLock()
        private var instant: Duration = .zero
        private var waiters: [UUID: Waiter] = [:]
        private var cancelled: Set<UUID> = []
        var didRegister: @Sendable () -> Void = {}

        var clock: InAppBannerClock {
            InAppBannerClock(now: { [self] in lock.withLock { instant } }, sleep: { [self] deadline in
                let id = UUID()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        let registered = lock.withLock {
                            if cancelled.remove(id) != nil || Task.isCancelled {
                                return 0
                            }
                            if deadline <= instant {
                                return 1
                            }
                            waiters[id] = Waiter(deadline: deadline, continuation: continuation)
                            return 2
                        }
                        switch registered {
                        case 2: didRegister()
                        case 1: continuation.resume()
                        default: continuation.resume(throwing: CancellationError())
                        }
                    }
                } onCancel: {
                    let waiter = lock.withLock { () -> Waiter? in
                        if let waiter = waiters.removeValue(forKey: id) {
                            return waiter
                        }
                        cancelled.insert(id)
                        return nil
                    }
                    waiter?.continuation.resume(throwing: CancellationError())
                }
            })
        }

        func advance(_ duration: Duration) {
            let ready = lock.withLock {
                instant += duration
                let ready = waiters.filter { $0.value.deadline <= instant }
                for id in ready.keys {
                    waiters.removeValue(forKey: id)
                }
                return ready.values.map(\.continuation)
            }
            for continuation in ready {
                continuation.resume()
            }
        }
    }
#endif
