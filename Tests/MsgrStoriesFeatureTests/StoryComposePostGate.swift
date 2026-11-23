import Foundation
@testable import MsgrStoriesFeature

/// MSGR-23.9-IOS: a post seam that holds a composer's post in flight. `waitUntilPosting` returns once the post reached
/// the seam; the post ends — failing when `failing` — only after `release`. Signal-driven, never a sleep.
final class StoryComposePostGate: @unchecked Sendable {
    private let lock = NSLock()
    private let failing: Bool
    private var started: CheckedContinuation<Void, Never>?
    private var hasStarted = false
    private var finish: CheckedContinuation<Void, Never>?
    private var released = false

    init(failing: Bool = false) {
        self.failing = failing
    }

    var seams: StoryComposeSeams {
        StoryComposeSeams(post: { [self] _ in
            await withCheckedContinuation { continuation in
                let (waiter, go) = lock.withLock { () -> (CheckedContinuation<Void, Never>?, Bool) in
                    hasStarted = true
                    let waiter = started
                    started = nil
                    if released {
                        return (waiter, true)
                    }
                    finish = continuation
                    return (waiter, false)
                }
                waiter?.resume()
                if go {
                    continuation.resume()
                }
            }
            if failing {
                throw StoryPostFailure.unavailable
            }
        })
    }

    /// Returns once a post reached the seam.
    func waitUntilPosting() async {
        await withCheckedContinuation { continuation in
            let reached = lock.withLock { () -> Bool in
                if hasStarted {
                    return true
                }
                started = continuation
                return false
            }
            if reached {
                continuation.resume()
            }
        }
    }

    /// Lets the held post (and any later one) end.
    func release() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            let waiter = finish
            finish = nil
            return waiter
        }
        waiter?.resume()
    }
}
