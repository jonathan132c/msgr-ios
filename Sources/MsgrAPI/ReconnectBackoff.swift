import Foundation

/// The reconnect schedule of the live-delivery websocket (MSGR-4.7-IOS): after `n` consecutive failures the next
/// attempt waits 2^(n-1) seconds — 1 s, 2 s, 4 s, … — capped at 60 s, then `jitter` spreads it by ±20 % so a fleet of
/// clients dropped together does not reconnect together. The count resets after a successfully handled frame.
public enum ReconnectBackoff {
    /// Sleeps for one delay; throwing (for example `CancellationError`) stops the reconnect loop.
    public typealias Sleeper = @Sendable (Duration) async throws -> Void

    /// Spreads one delay; the live value is `randomJitter`, tests inject `noJitter`.
    public typealias Jitter = @Sendable (Duration) -> Duration

    /// The longest delay between two attempts.
    public static let cap: Duration = .seconds(60)

    /// How far `randomJitter` moves a delay either way, as a fraction.
    public static let jitterFraction = 0.2

    /// `Task.sleep(for:)`.
    public static let taskSleep: Sleeper = { delay in
        try await Task.sleep(for: delay)
    }

    /// Multiplies the delay by a uniformly random factor in 0.8 ... 1.2.
    public static let randomJitter: Jitter = { delay in
        delay * Double.random(in: (1 - jitterFraction) ... (1 + jitterFraction))
    }

    /// The identity: the exact schedule, for tests.
    public static let noJitter: Jitter = { $0 }

    /// The delay before the next attempt after `failures` consecutive failures (1 or more): 2^(failures-1) seconds,
    /// capped at `cap`.
    public static func delay(afterFailures failures: Int) -> Duration {
        let exponent = max(0, failures - 1)
        guard exponent < 6 else { return cap }
        return min(.seconds(1 << exponent), cap)
    }
}
