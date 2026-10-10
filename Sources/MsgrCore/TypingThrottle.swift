import Foundation

/// What the composer should tell the peer about typing.
public enum TypingAction: String, Equatable, Hashable, Sendable {
    case started
    case stopped
}

/// The typing-indicator schedule (MSGR-4.6-IOS), as a pure value so every edge is testable without a clock:
///
/// - `started` is sent at most once every `startedInterval` (10 s) while the composer keeps changing;
/// - `stopped` is sent once the composer has been idle for `idleStop` (5 s), and on send — but only after a `started`
///   went out, so the peer never sees a `stopped` without a `started`;
/// - an incoming `started` shows for `incomingDisplay` (15 s) and then clears, even if no `stopped` arrives.
///
/// Whether typing indicators are sent at all is `PrivacyPreferences.typingIndicators`, checked by the sender; this type
/// only decides WHEN.
public struct TypingThrottle: Equatable, Sendable {
    /// The shortest gap between two `started` sends while the composer changes.
    public static let startedInterval: TimeInterval = 10
    /// Idle time after the last change before `stopped` is sent.
    public static let idleStop: TimeInterval = 5
    /// How long an incoming `started` stays visible without a refresh.
    public static let incomingDisplay: TimeInterval = 15

    /// When the last `started` was sent, while the peer believes we are typing; nil otherwise.
    public private(set) var lastStartedAt: Date?
    /// When the composer last changed, while typing.
    public private(set) var lastChangeAt: Date?

    public init() {}

    /// The composer's text changed at `now`: `.started` when none is outstanding or the last one is 10 s old.
    public mutating func composerChanged(at now: Date) -> TypingAction? {
        lastChangeAt = now
        if let lastStartedAt, now.timeIntervalSince(lastStartedAt) < Self.startedInterval {
            return nil
        }
        lastStartedAt = now
        return .started
    }

    /// A periodic check at `now`: `.stopped` once the composer has been idle for `idleStop` after a `started`.
    public mutating func tick(at now: Date) -> TypingAction? {
        guard lastStartedAt != nil, let lastChangeAt, now.timeIntervalSince(lastChangeAt) >= Self.idleStop else {
            return nil
        }
        reset()
        return .stopped
    }

    /// The message was sent at `now`: `.stopped` when a `started` is outstanding, else nothing.
    public mutating func messageSent(at _: Date) -> TypingAction? {
        guard lastStartedAt != nil else { return nil }
        reset()
        return .stopped
    }

    /// Whether an incoming `started` received at `since` is still shown at `now` (strictly under 15 s old).
    public static func isIncomingVisible(since: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(since)
        return age >= 0 && age < incomingDisplay
    }

    private mutating func reset() {
        lastStartedAt = nil
        lastChangeAt = nil
    }
}
