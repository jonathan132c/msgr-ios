import Foundation
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage

extension DeliveryModel {
    /// The longest a new-text notification waits for the peer's profile (inside the push wake's budget).
    static let profileWaitBudget: Duration = .seconds(2)

    /// Runs `work` on its own task and waits for it at most `budget`: whichever finishes first — the work or the
    /// budget — ends the wait. The work itself is never cancelled by the wait running out (a cancelled fetch would be
    /// recorded as a failure), and the wait never outlasts the budget (a task group would, since it waits for every
    /// child, and awaiting a task's value is not cancellable).
    nonisolated static func waitBriefly(
        _ budget: Duration,
        sleep: @escaping UploadBackoff.Sleeper,
        _ work: @escaping @Sendable () async -> Void
    ) async {
        let running = Task { await work() }
        let first = FirstFinisher()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            first.arm(continuation)
            Task {
                await running.value
                first.finish()
            }
            let timer = Task {
                try? await sleep(budget)
                first.finish()
            }
            first.onFinish { timer.cancel() }
        }
    }

    /// The notification title for `messageID` ("Unknown" when untitled), looked up OFF the main actor: `lookup` is a
    /// synchronous database read that can wait behind an envelope's write.
    nonisolated static func notificationTitle(
        messageID: String,
        lookup: @escaping @Sendable (String) -> String?
    ) async -> String {
        await Task.detached { ConversationPresenter.name(lookup(messageID)) }.value
    }

    /// MSGR-4.21-IOS: whether the Notification Service Extension already announced `messageID`, read OFF the main
    /// actor; an unreadable answer (nil) is "not announced", so a message is never left without any notification.
    nonisolated static func extensionNotified(
        messageID: String,
        lookup: @escaping @Sendable (String) -> Bool?
    ) async -> Bool {
        await Task.detached { lookup(messageID) == true }.value
    }

    /// MSGR-4.27-IOS: records `messageID` as already notified (`extension_notified`), off the main actor, so a later
    /// alert push's extension never announces it a second time. An unwritable mark is dropped: the worst case is a
    /// repeat, never a missing notification.
    nonisolated static func markAnnounced(_ messageID: String, in messages: MessageStore) async {
        await Task.detached { try? messages.markExtensionNotified(messageIDs: [messageID]) }.value
    }
}

/// Resumes one continuation exactly once, for whichever of several racers finishes first.
private final class FirstFinisher: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false
    private var cleanup: (@Sendable () -> Void)?

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    /// Runs `body` once the race is decided (at once if it already is).
    func onFinish(_ body: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock {
            guard !finished else { return true }
            cleanup = body
            return false
        }
        if runNow {
            body()
        }
    }

    func finish() {
        let (resume, cleanup) = lock.withLock { () -> (CheckedContinuation<Void, Never>?, (@Sendable () -> Void)?) in
            guard !finished else { return (nil, nil) }
            finished = true
            defer {
                continuation = nil
                self.cleanup = nil
            }
            return (continuation, self.cleanup)
        }
        resume?.resume()
        cleanup?()
    }
}
