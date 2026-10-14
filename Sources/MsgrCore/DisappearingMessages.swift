import Foundation

/// The disappearing-message timer (MSGR-5.3-IOS): the Timer artboard's options, their labels, the custom-duration
/// bounds and the timer-change system-row text, as pure values so both clients and every screen agree.
///
/// Invariants:
/// - `presets` is the artboard's order: Off, 30 seconds, 5 minutes, 1 hour, 8 hours, 1 day, 1 week, 4 weeks (the ninth
///   row, Custom time, is `Option.custom`).
/// - A timer of `0` (or nil) is Off; a custom timer lies in `customRange` (1 second up to 4 weeks).
/// - A message is excluded from backups exactly when its conversation's timer is set and under 1 day
///   (`excludesFromBackup`), for MSGR-9.3-IOS to honour.
public enum DisappearingTimer {
    /// Seconds in one minute, hour, day and week.
    public static let minute = 60
    public static let hour = 3600
    public static let day = 86400
    public static let week = 604_800

    /// The off value: no timer.
    public static let off = 0
    /// The preset durations in the artboard's order, Off first.
    public static let presets: [Int] = [0, 30, 300, 3600, 28800, 86400, 604_800, 2_419_200]
    /// The longest timer (4 weeks), also the custom picker's upper bound.
    public static let maximumSeconds = 2_419_200
    /// The custom picker's bounds: 1 second up to 4 weeks.
    public static let customRange: ClosedRange<Int> = 1 ... maximumSeconds
    /// Timers strictly under this many seconds (1 day) are never backed up.
    public static let backupThreshold = day

    /// One row of the Timer screen's radio list.
    public enum Option: Equatable, Hashable, Sendable {
        /// A preset duration (0 is Off).
        case preset(Int)
        /// Custom time: opens the duration picker.
        case custom

        /// The row's label exactly as the artboard spells it.
        public var label: String {
            switch self {
            case let .preset(seconds): DisappearingTimer.label(seconds: seconds)
            case .custom: "Custom time"
            }
        }
    }

    /// The nine rows in the artboard's order.
    public static let options: [Option] = presets.map(Option.preset) + [.custom]

    /// The option a stored timer selects: its preset when it is one, Custom time otherwise (nil and 0 are Off).
    public static func option(for seconds: Int?) -> Option {
        let value = normalized(seconds)
        return presets.contains(value) ? .preset(value) : .custom
    }

    /// `seconds` as a stored timer: nil and non-positive values are Off (0), longer than 4 weeks is capped.
    public static func normalized(_ seconds: Int?) -> Int {
        guard let seconds, seconds > 0 else { return off }
        return min(seconds, maximumSeconds)
    }

    /// Whether `seconds` (nil = off) is an active timer.
    public static func isOn(_ seconds: Int?) -> Bool {
        normalized(seconds) > 0
    }

    /// The human label of a timer: "Off", "30 seconds", "5 minutes", "1 hour", "8 hours", "1 day", "1 week",
    /// "4 weeks"; a custom duration uses the largest unit that divides it evenly ("90 seconds", "2 hours").
    public static func label(seconds: Int?) -> String {
        let value = normalized(seconds)
        guard value > 0 else { return "Off" }
        let units: [(Int, String)] = [(week, "week"), (day, "day"), (hour, "hour"), (minute, "minute")]
        for (size, name) in units where value % size == 0 {
            return plural(value / size, name)
        }
        return plural(value, "second")
    }

    /// Whether a message in a conversation with this timer is excluded from backups (set and under 1 day).
    public static func excludesFromBackup(timerSeconds: Int?) -> Bool {
        let value = normalized(timerSeconds)
        return value > 0 && value < backupThreshold
    }

    /// The system row this device inserts when it changes the timer: "You set disappearing messages to 1 week" or
    /// "You turned off disappearing messages".
    public static func localChangeText(seconds: Int?) -> String {
        changeText(actor: "You", seconds: seconds)
    }

    /// The system row inserted when the peer `name` changes the timer: "<Name> set disappearing messages to …" or
    /// "<Name> turned off disappearing messages".
    public static func remoteChangeText(name: String, seconds: Int?) -> String {
        changeText(actor: name, seconds: seconds)
    }

    /// The conversation header's subtitle: "Disappears after 1 week" while a timer is set, "" otherwise.
    public static func subtitle(seconds: Int?) -> String {
        isOn(seconds) ? "Disappears after \(label(seconds: seconds))" : ""
    }

    private static func changeText(actor: String, seconds: Int?) -> String {
        isOn(seconds)
            ? "\(actor) set disappearing messages to \(label(seconds: seconds))"
            : "\(actor) turned off disappearing messages"
    }

    private static func plural(_ count: Int, _ unit: String) -> String {
        "\(count) \(unit)\(count == 1 ? "" : "s")"
    }
}

/// When a disappearing message expires (MSGR-5.3-IOS), as pure functions of injected instants so both rules are
/// testable without a clock:
///
/// - an outgoing message expires `timer` after it was SENT (the countdown starts when you send);
/// - an incoming message expires `timer` after it was READ (the countdown starts when they read it), and has no expiry
///   until then. The timer is the SENDER's (`expire_timer_seconds` in the content), so a lagging local setting never
///   changes it.
///
/// A nil or non-positive timer never expires.
public enum ExpiryRule {
    /// `sentAt + timerSeconds`, or nil when there is no timer.
    public static func outgoingExpiry(sentAt: Date, timerSeconds: Int?) -> Date? {
        guard DisappearingTimer.isOn(timerSeconds) else { return nil }
        return sentAt.addingTimeInterval(TimeInterval(DisappearingTimer.normalized(timerSeconds)))
    }

    /// `readAt + timerSeconds` once read; nil before the read or when there is no timer.
    public static func incomingExpiry(readAt: Date?, timerSeconds: Int?) -> Date? {
        guard let readAt, DisappearingTimer.isOn(timerSeconds) else { return nil }
        return readAt.addingTimeInterval(TimeInterval(DisappearingTimer.normalized(timerSeconds)))
    }

    /// Whether a message expiring at `expiresAt` is due at `now` (expired at or before `now`).
    public static func isExpired(_ expiresAt: Date?, now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}
