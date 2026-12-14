import Foundation
import MsgrStorage

/// Sends this device's lock state to each peer when it changes (MSGR-33.16-IOS, docs/content-schema.md).
///
/// Invariants:
/// - While active it watches `MessageStore.screenshotLockReportUpdates()` — the chats whose lock state differs from the
///   last one this device sent — and every non-empty emission runs one pass of `MessageSender.reportScreenshotLocks`.
///   The first emission after `activate` is the first evaluation after install (and, later, the retry of a report that
///   failed): a chat never reported counts as "not locked", so only an already-locked chat reports.
/// - A pass is single flight: a trigger that arrives while one runs waits for it and asks for exactly one more pass
///   after it, which re-reads what is still pending — so concurrent triggers never send the same state twice.
/// - Only the app builds a reporter; the Notification Service Extension never does. A pass that cannot build its sender
///   or whose send fails leaves the chat pending (nothing is recorded as sent); the next state change or foreground
///   activation retries it. Nothing here logs.
public actor ScreenshotLockReporter {
    private let makeStore: @Sendable () throws -> MessageStore
    private let makeSender: @Sendable () throws -> MessageSender
    private var sender: MessageSender?
    private var observation: Task<Void, Never>?
    private var inflight: Task<Void, Never>?
    private var rerun = false

    public init(
        makeStore: @escaping @Sendable () throws -> MessageStore,
        makeSender: @escaping @Sendable () throws -> MessageSender
    ) {
        self.makeStore = makeStore
        self.makeSender = makeSender
    }

    /// The app became active: evaluate now and keep watching. Already watching: just run a pass (a retry).
    public func activate() {
        guard observation == nil else {
            Task { await pass() }
            return
        }
        guard let store = try? makeStore() else { return }
        let updates = store.screenshotLockReportUpdates()
        observation = Task { [weak self] in
            for await reports in updates {
                guard !Task.isCancelled, let self else { return }
                if !reports.isEmpty {
                    await pass()
                }
            }
        }
    }

    /// The app left the foreground (or the account is going away): stop watching.
    public func deactivate() {
        observation?.cancel()
        observation = nil
    }

    /// Reports every chat whose lock state changed, once; returns when the pass (and any pass it queued) finished.
    public func pass() async {
        if let inflight {
            rerun = true
            await inflight.value
            return
        }
        let task = Task { await runPasses() }
        inflight = task
        await task.value
    }

    private func runPasses() async {
        repeat {
            rerun = false
            await sendPending()
        } while rerun
        inflight = nil
    }

    private func sendPending() async {
        guard let sender = try? resolveSender() else { return }
        _ = try? await sender.reportScreenshotLocks()
    }

    private func resolveSender() throws -> MessageSender {
        if let sender {
            return sender
        }
        let built = try makeSender()
        sender = built
        return built
    }
}
