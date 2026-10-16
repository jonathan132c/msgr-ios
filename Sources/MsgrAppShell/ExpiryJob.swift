import Foundation
import MsgrStorage

/// A one-shot timer the expiry job arms; cancelling it before it fires means it never fires.
protocol ExpiryTimer: Sendable {
    func cancel()
}

/// Makes the expiry job's timers: `DispatchExpiryTimers` in the app, a manual fake in tests (which fire it by hand,
/// so no test waits on a real clock).
protocol ExpiryTimerScheduling: Sendable {
    /// Calls `fire` once, `delay` seconds from now (at once when `delay` <= 0), unless cancelled first.
    func schedule(after delay: TimeInterval, _ fire: @escaping @Sendable () -> Void) -> any ExpiryTimer
}

/// `DispatchSourceTimer`s on the main queue.
struct DispatchExpiryTimers: ExpiryTimerScheduling {
    func schedule(after delay: TimeInterval, _ fire: @escaping @Sendable () -> Void) -> any ExpiryTimer {
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + max(delay, 0), leeway: .milliseconds(100))
        source.setEventHandler(handler: fire)
        source.resume()
        return DispatchExpiryTimer(source: source)
    }
}

/// `@unchecked Sendable`: a `DispatchSourceTimer` is thread-safe to cancel; it is never mutated after creation.
private final class DispatchExpiryTimer: ExpiryTimer, @unchecked Sendable {
    private let source: any DispatchSourceTimer

    init(source: any DispatchSourceTimer) {
        self.source = source
    }

    func cancel() {
        source.cancel()
    }
}

/// Deletes disappearing messages when they expire (MSGR-5.3-IOS).
///
/// Invariants:
/// - While the app is active (`activate`) one timer is armed to the nearest `expires_at` (`MessageStore.nextExpiries`
///   re-arms it after every write that moves it: a send, a read, a sweep) and its firing sweeps; `deactivate` cancels
///   it. Every activation (each return to the foreground) sweeps at once, and so does every envelope batch
///   (`DeliveryModel`).
/// - A sweep is `MessageStore.deleteExpired(now:)` — the rows, their attachment files and the quotes of them — run off
///   the main actor. A failed sweep is retried by the next trigger.
/// - At launch `purge` deletes what expired while the app was closed, inside the shared database's open, so the chat
///   list never renders an expired row.
/// - `now` and the timers are injected, so tests drive the job without waiting. Nothing here logs.
@MainActor
final class ExpiryJob {
    private let makeStore: @Sendable () throws -> MessageStore
    private let now: @Sendable () -> Date
    private let timers: any ExpiryTimerScheduling
    private var isActive = false
    private var timer: (any ExpiryTimer)?
    private var observation: Task<Void, Never>?
    /// The latest sweep, so a caller (a test) can await its outcome.
    private(set) var lastSweep: Task<Void, Never>?
    /// The expiry the armed timer fires at, or nil when none is armed.
    private(set) var armedFor: Date?

    init(
        makeStore: @escaping @Sendable () throws -> MessageStore,
        now: @escaping @Sendable () -> Date = { Date() },
        timers: any ExpiryTimerScheduling = DispatchExpiryTimers()
    ) {
        self.makeStore = makeStore
        self.now = now
        self.timers = timers
    }

    /// The app became active: sweep now and keep a timer armed to the nearest expiry.
    func activate() {
        isActive = true
        if observation == nil, let store = try? makeStore() {
            let stream = store.nextExpiries()
            observation = Task { [weak self] in
                do {
                    for try await next in stream {
                        guard !Task.isCancelled, let self else { return }
                        arm(next)
                    }
                } catch {
                    guard let self else { return }
                    observation = nil
                }
            }
        }
        sweep()
    }

    /// The app left the foreground: no timer runs until the next activation.
    func deactivate() {
        isActive = false
        observation?.cancel()
        observation = nil
        disarm()
    }

    /// Deletes everything expired by now, off the main actor, then re-arms to the next expiry (also re-armed by the
    /// observation; an expiry still due after a failed delete is left to the next trigger, never spun on).
    @discardableResult
    func sweep() -> Task<Void, Never> {
        let makeStore = makeStore
        let now = now
        let task = Task { [weak self] in
            let next = await Task.detached { () -> Date? in
                guard let store = try? makeStore() else { return nil }
                _ = try? store.deleteExpired(now: now())
                return try? store.nextExpiry()
            }.value
            guard let self, let next, next > now() else { return }
            arm(next)
        }
        lastSweep = task
        return task
    }

    /// Deletes what expired before `now` from a freshly opened `database` (the launch purge), and the expired
    /// messages' files through `attachmentFiles`. Never throws: a failure leaves the rows for the next sweep.
    nonisolated static func purge(
        _ database: MsgrDatabase,
        attachmentFiles: any AttachmentFileRemoving,
        now: Date
    ) {
        _ = try? MessageStore(database: database, attachmentFiles: attachmentFiles).deleteExpired(now: now)
    }

    private func arm(_ next: Date?) {
        disarm()
        guard isActive, let next else { return }
        armedFor = next
        timer = timers.schedule(after: next.timeIntervalSince(now())) { [weak self] in
            Task { @MainActor [weak self] in self?.fired() }
        }
    }

    /// The armed timer fired: sweep, while still active.
    private func fired() {
        guard isActive else { return }
        armedFor = nil
        sweep()
    }

    private func disarm() {
        timer?.cancel()
        timer = nil
        armedFor = nil
    }
}

extension AppEnvironment {
    /// The disappearing-message deletion job (MSGR-5.3-IOS) over the shared database: one per registered shell,
    /// activated while the app is active; expired messages' attachment files go with them (MSGR-5.5-IOS). A UI-test
    /// launch gets one too (it only deletes local rows and files).
    @MainActor
    func makeExpiryJob() -> ExpiryJob {
        let launchDatabase = database
        let files = attachmentFiles
        return ExpiryJob(makeStore: { try MessageStore(database: launchDatabase.database(), attachmentFiles: files) })
    }
}
