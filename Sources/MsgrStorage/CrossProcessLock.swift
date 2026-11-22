import Foundation

/// A lock that may be held across processes while one envelope is decrypted and stored (MSGR-4.21-IOS).
///
/// Invariant every conformer holds: `acquire` waits at most `timeout` and answers false instead of blocking longer;
/// `release` after a successful `acquire` frees it; `release` without one is a no-op.
public protocol DeliveryLocking: Sendable {
    func acquire(timeout: Duration) async -> Bool
    func release()
}

/// MSGR-4.21-IOS: the app and its Notification Service Extension drain the SAME mailbox into the SAME database, so
/// every envelope is processed under this exclusive `flock(2)` on a file in the App Group container. The holder checks
/// `processed_envelopes`, decrypts and commits; the other process waits, then sees the guid as a duplicate — so no
/// ciphertext is ever decrypted twice (a second decrypt would fail on the advanced ratchet) and no message is stored
/// twice. The wait is bounded: a lock still held at `timeout` answers false (the caller leaves the envelope queued
/// and, in the extension, shows the original alert).
///
/// The lock belongs to an open file description, so two instances in ONE process exclude each other as two processes
/// do (what the tests use); the kernel drops it if the holder dies. `@unchecked Sendable`: the mutable descriptor is
/// guarded by `lock`. Nothing here logs.
public final class CrossProcessLock: DeliveryLocking, @unchecked Sendable {
    public let url: URL
    /// How often a held lock is retried while waiting.
    private let pollInterval: Duration
    private let lock = NSLock()
    private var descriptor: Int32 = -1

    public init(url: URL, pollInterval: Duration = .milliseconds(20)) {
        self.url = url
        self.pollInterval = pollInterval
    }

    deinit {
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    public func acquire(timeout: Duration) async -> Bool {
        await acquire(deadline: ContinuousClock.now.advanced(by: timeout))
    }

    /// MSGR-4.27-IOS: an announcement already in flight must finish before another process decides its notification.
    /// Unlike an envelope (which can stay queued), timing out here would either drop a silent wake's only banner or
    /// show the original push beside a pending app banner. Wait for ownership until released, cancelled or a file
    /// error occurs. The extension cancels this wait when stopped; envelope callers keep their bounded `acquire`.
    public func acquireForNotification() async -> Bool {
        await acquire(deadline: nil)
    }

    private func acquire(deadline: ContinuousClock.Instant?) async -> Bool {
        while !Task.isCancelled {
            switch tryAcquire() {
            case .acquired:
                return true
            case .failed:
                return false
            case .busy:
                if let deadline, ContinuousClock.now >= deadline {
                    return false
                }
                do {
                    try await Task.sleep(for: pollInterval)
                } catch {
                    return false
                }
            }
        }
        return false
    }

    public func release() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }
    }

    /// Whether this instance currently holds the lock.
    public var isHeld: Bool {
        lock.withLock { descriptor >= 0 }
    }

    private enum Attempt {
        case acquired, busy, failed
    }

    private func tryAcquire() -> Attempt {
        lock.withLock {
            guard descriptor < 0 else { return .acquired }
            let opened = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard opened >= 0 else { return .failed }
            if flock(opened, LOCK_EX | LOCK_NB) == 0 {
                descriptor = opened
                return .acquired
            }
            let reason = errno
            close(opened)
            return reason == EWOULDBLOCK ? .busy : .failed
        }
    }
}
