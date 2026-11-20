import Foundation

/// The process's stop switch for backup runs (MSGR-9.7-IOS): Turn off must cancel pending and in-progress work and wait
/// for it to SETTLE before `DELETE /backups`, so a late upload can never recreate the deleted backup.
///
/// Every `BackupRunner.run()` registers here for its whole duration and runs its work in a child task the gate can
/// cancel. `stop()` refuses new runs (they throw `.busy` before anything is built or sent), cancels every registered
/// run and returns only once each has ended; the runner re-checks the gate before the upload-url request, before the
/// PUT and before recording success, so a stopped run neither uploads nor records On. `resume()` lifts the stop.
///
/// Thread-safe; nothing here logs.
public final class BackupRunGate: @unchecked Sendable {
    /// The gate production runs and Turn off share.
    public static let shared = BackupRunGate()

    private let lock = NSLock()
    private var stops = 0
    private var running: [UUID: @Sendable () -> Void] = [:]
    private var settled: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Whether a stop is in force (new runs are refused, registered ones were cancelled).
    public var isStopped: Bool {
        lock.withLock { stops > 0 }
    }

    /// How many runs are registered right now.
    public var runningCount: Int {
        lock.withLock { running.count }
    }

    /// Refuses new runs, cancels every registered one, and returns once all of them have ended.
    public func stop() async {
        let cancels: [@Sendable () -> Void] = lock.withLock {
            stops += 1
            return Array(running.values)
        }
        for cancel in cancels {
            cancel()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                guard !running.isEmpty else { return true }
                settled.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    /// Lifts one `stop()`; runs are accepted again once every stop has been lifted.
    public func resume() {
        lock.withLock { stops = max(0, stops - 1) }
    }

    /// Registers a run with its cancel action; nil (refused) while stopped.
    func begin(cancel: @escaping @Sendable () -> Void) -> UUID? {
        lock.withLock {
            guard stops == 0 else { return nil }
            let id = UUID()
            running[id] = cancel
            return id
        }
    }

    /// The run `id` ended; wakes `stop()` once no run is left.
    func end(_ id: UUID) {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            running[id] = nil
            guard running.isEmpty else { return [] }
            defer { settled = [] }
            return settled
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}

extension BackupRunner {
    /// Runs `work` registered on `gate` in a child task the gate's `stop()` cancels; a refused registration is `.busy`.
    /// Cancelling the task awaiting this (the scheduled task's expiry) cancels the work too.
    func gated(
        _ work: @escaping @Sendable () async throws(BackupRunFailure) -> Int64
    ) async throws(BackupRunFailure) -> Int64 {
        let handle = CancelHandle()
        guard let id = gate.begin(cancel: { handle.cancel() }) else { throw .busy }
        defer { gate.end(id) }
        let task = Task { () async throws -> Int64 in try await work() }
        handle.attach(task)
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            handle.cancel()
        }
        switch result {
        case let .success(value):
            return value
        case let .failure(error):
            throw (error as? BackupRunFailure) ?? .uploadFailed
        }
    }

    /// Cancels the run's task once it exists, or as soon as it is attached when the stop came first.
    private final class CancelHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Int64, any Error>?
        private var cancelled = false

        func attach(_ task: Task<Int64, any Error>) {
            let cancelNow: Bool = lock.withLock {
                self.task = task
                return cancelled
            }
            if cancelNow {
                task.cancel()
            }
        }

        func cancel() {
            let task: Task<Int64, any Error>? = lock.withLock {
                cancelled = true
                return self.task
            }
            task?.cancel()
        }
    }

    /// A cooperative checkpoint: a stopped gate or a cancelled run ends here with `failure`.
    func checkpoint(_ failure: BackupRunFailure) throws(BackupRunFailure) {
        if gate.isStopped || Task.isCancelled {
            throw failure
        }
    }
}
