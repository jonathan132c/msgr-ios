import Foundation

/// The wall clock `PreKeyManager` reads: record timestamps, the 48-hour rotation check and the 30-day prune all come
/// from `now`, so tests inject a clock instead of waiting.
public struct PreKeyClock: Sendable {
    public let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date) {
        self.now = now
    }

    /// The system clock.
    public static let system = PreKeyClock { Date() }

    /// `now` as milliseconds since the epoch (libsignal record timestamps and `prekey_state` use this unit); a date
    /// before 1970 reads as 0.
    var nowMilliseconds: UInt64 {
        UInt64(max(0, (now().timeIntervalSince1970 * 1000).rounded(.down)))
    }
}
