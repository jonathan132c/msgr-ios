import Foundation

/// How a share ended (MSGR-28.4-IOS); the extension's principal class maps it onto its extension context.
public enum ShareOutcome: Equatable, Sendable {
    /// Written to the encrypted store for the chosen conversation: `completeRequest`.
    case sent
    /// The user tapped Cancel: nothing was read, sealed or written. `cancelRequest`.
    case cancelled
    /// The system is ending the extension (memory pressure, expiry) mid-share: whatever was sealed was deleted and
    /// nothing was written. `cancelRequest`.
    case aborted
    /// The share could not be written (`ShareOutboxError`); nothing was written. `cancelRequest`.
    case failed(ShareOutboxError)
}

/// The share extension's whole behaviour between the conversation picker and the extension context, kept free of
/// UIKit so `swift test` drives it with real `NSItemProvider`s (MSGR-28.4-IOS).
///
/// Invariants:
/// - Content is read only AFTER a conversation is chosen (`send`), and only through `SharedItemLoader` into the ONE
///   `ShareOutbox`; an explicit Cancel before that (`cancel`) touches nothing at all.
/// - An explicit Cancel and a system abort are distinct: `abort` (memory warning, expiry) can land while an image is
///   being sealed, and then the sealed file is deleted and no row is written — the share ends `.aborted`, never
///   `.sent`.
/// - A share runs at most once; every later `send` / `cancel` answers the first outcome.
/// - Nothing here logs.
public final class ShareFlow: @unchecked Sendable {
    private let outbox: ShareOutbox
    private let providers: [NSItemProvider]
    private let lock = NSLock()
    private var aborted = false
    private var outcome: ShareOutcome?
    private var running = false

    public init(outbox: ShareOutbox, providers: [NSItemProvider]) {
        self.outbox = outbox
        self.providers = providers
    }

    /// Reads, seals and writes the shared content for `conversationID`.
    public func send(to conversationID: String) async -> ShareOutcome {
        if let settled = begin() {
            return settled
        }
        let isAborted: @Sendable () -> Bool = { [weak self] in self?.isAborted ?? true }
        let result: ShareOutcome
        do {
            let items = try await SharedItemLoader.load(providers, outbox: outbox, isCancelled: isAborted)
            try outbox.submit(items, conversationID: conversationID, isCancelled: isAborted)
            result = .sent
        } catch {
            result = error == .cancelled && isAborted() ? .aborted : .failed(error)
        }
        return settle(result)
    }

    /// The user's Cancel. Before a send it ends the share with nothing touched; once a send runs it is ignored (the
    /// send's own outcome stands).
    @discardableResult
    public func cancel() -> ShareOutcome {
        lock.withLock {
            if let outcome {
                return outcome
            }
            guard !running else { return .cancelled }
            outcome = .cancelled
            return .cancelled
        }
    }

    /// The system is ending the extension: a running send stops at its next step, deletes what it sealed and writes
    /// nothing; without one, the share simply ends.
    public func abort() {
        lock.withLock {
            aborted = true
            if !running, outcome == nil {
                outcome = .aborted
            }
        }
    }

    private var isAborted: Bool {
        lock.withLock { aborted }
    }

    private func begin() -> ShareOutcome? {
        lock.withLock {
            if let outcome {
                return outcome
            }
            // A second send while the first runs never starts another write.
            guard !running else { return .failed(.cancelled) }
            if aborted {
                outcome = .aborted
                return .aborted
            }
            running = true
            return nil
        }
    }

    private func settle(_ result: ShareOutcome) -> ShareOutcome {
        lock.withLock {
            running = false
            outcome = result
            return result
        }
    }
}
