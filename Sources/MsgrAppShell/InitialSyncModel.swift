import Foundation
import MsgrProtocol
import Observation

/// A newly linked device's wait for the phone's initial state (MSGR-32.13-IOS, docs/linked-initial-state.md
/// "Consumer"): it asks device 1 for the snapshot, shows `.syncing` until the store's completion marker exists, and
/// asks again when the phone stays silent.
///
/// Invariants:
/// - The overlay's ONLY dismissal is `.complete`, reached by the importer's `.completed` event or by the store already
///   holding the marker (a relaunch): not by the request being sent, some chunks arriving or a rejected response. A
///   rejected response sends the progress line back to the waiting line (its parts are gone) and changes nothing else.
/// - The request is sent once on `resume()`, then re-sent when no chunk arrived for the current delay: 60 s after the
///   last request or chunk, doubling to a 1 h cap, at most 8 unanswered expiries; a chunk resets the count and the
///   delay. This mirrors msgr-desktop's reference consumer (`src/main/sync.ts`).
/// - `stop()` (the app backgrounds, the account re-registers) cancels the timer and the listener and sends NOTHING;
///   `resume()` after it keeps the backoff and re-arms the timer for what is left of the current delay since the last
///   request or chunk (sending nothing at once), so foreground cycles never re-send early or reset the backoff.
/// - After the 8th unanswered expiry the cycle gives up and `isStalled` is set: the overlay stays (no marker) but says
///   so and offers Try again, whose `retry()` starts a fresh cycle (request now, 60 s); a chunk also clears it.
/// - The completion check, the request and the clock are injected, so tests drive every branch without a network, a
///   database or a real wait. Nothing here logs.
@MainActor
@Observable
final class InitialSyncModel {
    enum State: Equatable {
        /// The store has not been read yet: an opaque cover with no content hides the root while it is read
        /// (MSGR-11.255-IOS).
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
    /// The re-request cycle gave up after `maxUnanswered` expiries; only `retry()` or a chunk restarts it.
    private(set) var isStalled = false
    /// The completion check and first request `resume()` started; tests await it for a bounded, signalled finish.
    @ObservationIgnored private(set) var pending: Task<Void, Never>?

    @ObservationIgnored private let isComplete: @Sendable () async -> Bool
    @ObservationIgnored private let sendRequest: @Sendable () async -> Void
    @ObservationIgnored private let updates: @Sendable () -> AsyncStream<InitialStateProgress>
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored private let onCompleted: @MainActor () -> Void
    /// The re-request timer's task; tests await it to see the cycle end.
    @ObservationIgnored private(set) var timer: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var unanswered = 0
    @ObservationIgnored private var delay = InitialSyncModel.firstDelay
    /// When the last request went out or the last chunk arrived; kept across `stop()` / `resume()`.
    @ObservationIgnored private var lastActivity: ContinuousClock.Instant?

    init(
        isComplete: @escaping @Sendable () async -> Bool,
        sendRequest: @escaping @Sendable () async -> Void,
        updates: @escaping @Sendable () -> AsyncStream<InitialStateProgress>,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        onCompleted: @escaping @MainActor () -> Void = {}
    ) {
        self.isComplete = isComplete
        self.sendRequest = sendRequest
        self.updates = updates
        self.sleep = sleep
        self.now = now
        self.onCompleted = onCompleted
    }

    /// Whether the full-screen "Syncing with your phone" overlay shows.
    var isSyncing: Bool {
        if case .syncing = state {
            return true
        }
        return false
    }

    /// Starts (or continues, after `stop()`) the cycle: reads the completion marker, and while it is absent requests
    /// the snapshot at once and arms the re-request timer. After a `stop()` nothing is sent at once: the timer is
    /// re-armed for the rest of the current delay with the backoff kept, and a stalled cycle waits for `retry()`. A
    /// cycle already running is left alone.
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
            if let lastActivity {
                if !isStalled {
                    armTimer(firstWait: max(.zero, delay - (now() - lastActivity)))
                }
                return
            }
            unanswered = 0
            delay = Self.firstDelay
            sendNow()
            armTimer()
        }
    }

    /// Try again on the stalled overlay: a fresh cycle (request now, 60 s, the unanswered count reset). Nothing
    /// happens unless the cycle gave up while running.
    func retry() {
        guard isStalled, running, state != .complete else { return }
        isStalled = false
        unanswered = 0
        delay = Self.firstDelay
        sendNow()
        armTimer()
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
            lastActivity = now()
            isStalled = false
            if running {
                armTimer()
            }
        case .completed:
            finish()
        case .rejected:
            // Nothing was applied and no marker exists: the overlay stays and the timer asks again (neither it, the
            // unanswered count, the delay nor `isStalled` is touched). The refused response's parts are gone, so a
            // "Received N of M parts" line they left behind goes back to the waiting line; a rejection while
            // `.checking` leaves `.checking`. The importer is not changed to publish more: its completing chunk
            // publishes no `.receiving`, and one there would only turn the stale line into "M of M".
            if case .syncing = state {
                state = .syncing(received: 0, total: 0)
            }
        }
    }

    private func finish() {
        state = .complete
        isStalled = false
        running = false
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
        onCompleted()
    }

    private func sendNow() {
        requestCount += 1
        lastActivity = now()
        let send = sendRequest
        Task { await send() }
    }

    /// Arms the re-request timer; `firstWait` replaces the current delay for the first sleep only (a resume's rest).
    private func armTimer(firstWait: Duration? = nil) {
        timer?.cancel()
        let sleep = sleep
        timer = Task { [weak self] in
            var first = firstWait
            while !Task.isCancelled {
                guard let wait = first ?? self?.delay else { return }
                first = nil
                do {
                    try await sleep(wait)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, running, expire() else { return }
            }
        }
    }

    /// One unanswered expiry: re-requests and doubles the delay, or gives up after `maxUnanswered` (stalled).
    private func expire() -> Bool {
        unanswered += 1
        guard unanswered <= Self.maxUnanswered else {
            isStalled = true
            return false
        }
        sendNow()
        delay = min(delay * 2, Self.maxDelay)
        return true
    }
}
