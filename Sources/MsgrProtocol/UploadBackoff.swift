/// The retry schedule for prekey traffic that failed in a way a later attempt can fix (no connection, 5xx, 408, 429):
/// 1 s, 2 s, 4 s, 8 s, 16 s, 32 s, then 60 s for every later attempt. It never gives up on its own; the caller's task
/// being cancelled ends it (the default sleeper is `Task.sleep`, which throws on cancellation).
public enum UploadBackoff {
    /// Sleeps for one delay; throwing (for example `CancellationError`) stops the retry loop.
    public typealias Sleeper = @Sendable (Duration) async throws -> Void

    /// The longest delay between two attempts.
    public static let cap: Duration = .seconds(60)

    /// `Task.sleep(for:)`.
    public static let taskSleep: Sleeper = { delay in
        try await Task.sleep(for: delay)
    }

    /// The delay before the next attempt after `failures` consecutive failures (1 or more): 2^(failures-1) seconds,
    /// capped at `cap`.
    public static func delay(afterFailures failures: Int) -> Duration {
        let exponent = max(0, failures - 1)
        guard exponent < 6 else { return cap }
        return min(.seconds(1 << exponent), cap)
    }
}
