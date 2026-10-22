import Foundation
import MsgrConversationFeature
import XCTest

/// MSGR-5.13-IOS: `RecordingMessaging`'s scripted Generate preview — whether "Generate link previews" reads on, what a
/// fetch answers (nil: `.unavailable`), and whether it parks until released — counting every fetch and every
/// cancellation, so a test pins the SIGNAL (no fetch at all) rather than a handler. Tests wait on the counts' own
/// expectations, never a sleep.
final class FakeLinkPreviews: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var answer: LinkPreviewDraft?
    private var holds = false
    private var fetchCount = 0
    private var cancelledCount = 0
    private var waiters: [(count: Int, expectation: XCTestExpectation)] = []
    private var cancelWaiters: [(count: Int, expectation: XCTestExpectation)] = []
    private var cancelledIDs: Set<UUID> = []
    private var held: [UUID: CheckedContinuation<Void, any Error>] = [:]

    var isEnabled: Bool {
        lock.withLock { enabled }
    }

    /// How many times a fetch reached the fake.
    var fetches: Int {
        lock.withLock { fetchCount }
    }

    /// How many fetches ended by cancellation (Remove, a changed link, `stop()`).
    var cancellations: Int {
        lock.withLock { cancelledCount }
    }

    /// What the preference reads as, what a fetch answers and whether it parks until `release()`.
    func configure(enabled: Bool, answer: LinkPreviewDraft?, holds: Bool = false) {
        lock.withLock {
            self.enabled = enabled
            self.answer = answer
            self.holds = holds
        }
    }

    /// Fulfils `expectation` once `count` fetches reached the fake (now or later).
    func fulfill(_ expectation: XCTestExpectation, whenFetches count: Int) {
        let already = lock.withLock {
            if fetchCount >= count {
                return true
            }
            waiters.append((count, expectation))
            return false
        }
        if already {
            expectation.fulfill()
        }
    }

    /// Fulfils `expectation` once `count` fetches were cancelled (now or later).
    func fulfill(_ expectation: XCTestExpectation, whenCancellations count: Int) {
        let already = lock.withLock {
            if cancelledCount >= count {
                return true
            }
            cancelWaiters.append((count, expectation))
            return false
        }
        if already {
            expectation.fulfill()
        }
    }

    /// Ends every parked fetch: each answers what `configure` set.
    func release() {
        let parked = lock.withLock {
            defer { held.removeAll() }
            return Array(held.values)
        }
        parked.forEach { $0.resume() }
    }

    func generate(_ url: URL) async throws -> LinkPreviewDraft {
        let (parks, ready) = lock.withLock { () -> (Bool, [XCTestExpectation]) in
            fetchCount += 1
            let count = fetchCount
            let ready = waiters.filter { $0.count <= count }.map(\.expectation)
            waiters.removeAll { $0.count <= count }
            return (holds, ready)
        }
        ready.forEach { $0.fulfill() }
        if parks {
            try await park()
        }
        guard let scripted = lock.withLock({ self.answer }) else { throw LinkPreviewRefusal.unavailable }
        return LinkPreviewDraft(
            url: url,
            title: scripted.title,
            description: scripted.description,
            image: scripted.image
        )
    }

    /// Parks until `release()`, or throws `CancellationError` once the calling task is cancelled (also when the
    /// cancellation lands before the park).
    private func park() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = lock.withLock { () -> Bool in
                    guard !cancelledIDs.contains(id) else { return true }
                    held[id] = continuation
                    return false
                }
                if cancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let (continuation, ready) = lock.withLock {
                () -> (CheckedContinuation<Void, any Error>?, [XCTestExpectation]) in
                cancelledCount += 1
                cancelledIDs.insert(id)
                let count = cancelledCount
                let ready = cancelWaiters.filter { $0.count <= count }.map(\.expectation)
                cancelWaiters.removeAll { $0.count <= count }
                return (held.removeValue(forKey: id), ready)
            }
            continuation?.resume(throwing: CancellationError())
            ready.forEach { $0.fulfill() }
        }
    }
}
