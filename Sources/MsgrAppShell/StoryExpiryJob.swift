import Foundation
import MsgrStorage

/// Foreground-only nearest-expiry timer. Store creation, observation setup and deletion stay off the main actor.
@MainActor
final class StoryExpiryJob {
    private let makeStore: @Sendable () throws -> StoryStore
    private let now: @Sendable () -> Int64
    private let timers: any ExpiryTimerScheduling
    private let onSweep: @MainActor @Sendable () -> Void
    private var active = false
    private var timer: (any ExpiryTimer)?
    /// The current observation, also awaitable when opening fails before a stream can start.
    private(set) var observation: Task<Void, Never>?
    private var generation = UUID()
    private var knownExpiries: [Int64] = []
    private(set) var lastSweep: Task<Void, Never>?
    private(set) var armedFor: Int64?

    init(
        makeStore: @escaping @Sendable () throws -> StoryStore,
        now: @escaping @Sendable () -> Int64,
        timers: any ExpiryTimerScheduling = DispatchExpiryTimers(),
        onSweep: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.makeStore = makeStore
        self.now = now
        self.timers = timers
        self.onSweep = onSweep
    }

    func activate() {
        active = true
        let makeStore = makeStore
        if observation == nil {
            let token = generation
            observation = Task { [weak self] in
                let store = await Task.detached { try? makeStore() }.value
                guard !Task.isCancelled, self?.generation == token else { return }
                guard let store else {
                    self?.observation = nil
                    return
                }
                do {
                    for try await deadlines in store.nextExpiries() {
                        guard !Task.isCancelled, let self, generation == token else { return }
                        knownExpiries = deadlines
                        armNextKnown()
                    }
                } catch {
                    guard !Task.isCancelled, self?.generation == token else { return }
                    self?.observation = nil
                }
            }
        }
        sweep()
    }

    func deactivate() {
        active = false
        generation = UUID()
        observation?.cancel()
        observation = nil
        timer?.cancel()
        timer = nil
        armedFor = nil
    }

    @discardableResult
    func sweep() -> Task<Void, Never> {
        let makeStore = makeStore
        let now = now
        let task = Task { [weak self] in
            await Task.detached {
                guard let store = try? makeStore() else { return }
                _ = try? store.deleteExpired(now: now())
            }.value
            guard let self else { return }
            onSweep()
            // Use the current observation and clock; never a next-expiry captured before a newer insertion.
            armNextKnown()
        }
        lastSweep = task
        return task
    }

    private func armNextKnown() {
        arm(knownExpiries.first { $0 > now() })
    }

    private func arm(_ next: Int64?) {
        timer?.cancel()
        timer = nil
        armedFor = nil
        // A failed deletion never spins a zero-delay timer; foreground/appearance retries it.
        guard active, let next, next > now() else { return }
        armedFor = next
        timer = timers.schedule(after: Double(next - now()) / 1000) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, active else { return }
                sweep()
            }
        }
    }

    nonisolated static func purge(_ database: MsgrDatabase, attachmentFiles: any AttachmentFileRemoving, now: Int64) {
        _ = try? StoryStore(database: database, attachmentFiles: attachmentFiles).deleteExpired(now: now)
    }

    deinit {
        observation?.cancel()
        timer?.cancel()
    }
}
