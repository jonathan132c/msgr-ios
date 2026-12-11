import Foundation
import MsgrProtocol
import Observation

/// A newly linked device's wait for the phone's initial state (MSGR-32.13-IOS, docs/linked-initial-state.md
/// "Consumer"): it asks device 1 for the snapshot, shows `.syncing` until the store's completion marker exists, and
/// asks again when the phone stays silent.
///
/// Invariants:
/// - The overlay's ONLY dismissal is `.complete`, reached by the importer's `.completed` event or by the store already
///   holding the marker (a relaunch): not by the request being sent, some chunks arriving or a rejected response.
/// - The request is sent once on `resume()`, then re-sent when no chunk arrived for the current delay: 60 s after the
///   last request or chunk, doubling to a 1 h cap, at most 8 unanswered expiries; a chunk resets the count and the
///   delay. This mirrors msgr-desktop's reference consumer (`src/main/sync.ts`).
/// - `stop()` (the app backgrounds, the account re-registers) cancels the timer and the listener and sends NOTHING;
///   `resume()` starts the cycle again, unless the store reports completion.
/// - The completion check, the request and the clock are injected, so tests drive every branch without a network, a
///   database or a real wait. Nothing here logs.
@MainActor
@Observable
final class InitialSyncModel {
    enum State: Equatable {
        /// The store has not been read yet: nothing is drawn.
        case checking
        /// The import has not completed; `total` is 0 until the first chunk names it.
        case syncing(received: Int, total: Int)
        /// The completion marker exists.
        case complete
    }

    static let firstDelay: Duration = .seconds(60)
    static let maxDelay: Duration = .seconds(3600)
    static let maxUnanswered = 8

    private(set) var state: State = .checking
    /// How many requests this model started (the first one and every re-request).
    private(set) var requestCount = 0
    /// The completion check and first request `resume()` started; tests await it for a bounded, signalled finish.
    @ObservationIgnored private(set) var pending: Task<Void, Never>?

    @ObservationIgnored private let isComplete: @Sendable () async -> Bool
    @ObservationIgnored private let sendRequest: @Sendable () async -> Void
    @ObservationIgnored private let updates: @Sendable () -> AsyncStream<InitialStateProgress>
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let onCompleted: @MainActor () -> Void
    /// The re-request timer's task; tests await it to see the cycle end.
    @ObservationIgnored private(set) var timer: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var unanswered = 0
    @ObservationIgnored private var delay = InitialSyncModel.firstDelay

    init(
        isComplete: @escaping @Sendable () async -> Bool,
        sendRequest: @escaping @Sendable () async -> Void,
        updates: @escaping @Sendable () -> AsyncStream<InitialStateProgress>,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onCompleted: @escaping @MainActor () -> Void = {}
    ) {
        self.isComplete = isComplete
        self.sendRequest = sendRequest
        self.updates = updates
        self.sleep = sleep
        self.onCompleted = onCompleted
    }

    /// Whether the full-screen "Syncing with your phone" overlay shows.
    var isSyncing: Bool {
        if case .syncing = state {
            return true
        }
        return false
    }

    /// Starts (or restarts, after `stop()`) the cycle: reads the completion marker, and while it is absent requests the
    /// snapshot at once and arms the re-request timer. A cycle already running is left alone.
    func resume() {
        guard !running, state != .complete else { return }
        running = true
        listen()
        let isComplete = isComplete
        pending = Task { [weak self] in
            let done = await isComplete()
            guard let self, running, !Task.isCancelled else { return }
            guard !done else {
                finish()
                return
            }
            if state == .checking {
                state = .syncing(received: 0, total: 0)
            }
            unanswered = 0
            delay = Self.firstDelay
            sendNow()
            armTimer()
        }
    }

    /// The explicit stop (background, re-register): cancels the timer and the listener and sends nothing.
    func stop() {
        running = false
        pending?.cancel()
        pending = nil
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
    }

    // MARK: - Internals

    private func listen() {
        let stream = updates()
        listener = Task { [weak self] in
            for await progress in stream {
                guard let self, !Task.isCancelled else { return }
                apply(progress)
            }
        }
    }

    private func apply(_ progress: InitialStateProgress) {
        guard state != .complete else { return }
        switch progress {
        case let .receiving(received, total):
            state = .syncing(received: received, total: total)
            // A chunk is the phone answering: the unanswered count and the delay start over.
            unanswered = 0
            delay = Self.firstDelay
            if running {
                armTimer()
            }
        case .completed:
            finish()
        case .rejected:
            // Nothing was applied and no marker exists: the overlay stays and the timer asks again.
            break
        }
    }

    private func finish() {
        state = .complete
        running = false
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
        onCompleted()
    }

    private func sendNow() {
        requestCount += 1
        let send = sendRequest
        Task { await send() }
    }

    private func armTimer() {
        timer?.cancel()
        let sleep = sleep
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.delay else { return }
                do {
                    try await sleep(wait)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, running, expire() else { return }
            }
        }
    }

    /// One unanswered expiry: re-requests and doubles the delay, or gives up after `maxUnanswered`.
    private func expire() -> Bool {
        unanswered += 1
        guard unanswered <= Self.maxUnanswered else { return false }
        sendNow()
        delay = min(delay * 2, Self.maxDelay)
        return true
    }
}
