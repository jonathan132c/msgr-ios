/// A voice message's duration as the bubble's chip shows it (MSGR-5.5-IOS): `m:ss` ("0:42"), `h:mm:ss` from an hour.
/// Durations are integer milliseconds on the wire (docs/content-schema.md) and are rounded to the nearest second.
public enum VoiceDuration {
    public static func text(milliseconds: Int64) -> String {
        let seconds = (max(milliseconds, 0) + 500) / 1000
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let rest = seconds % 60
        let paddedSeconds = rest < 10 ? "0\(rest)" : "\(rest)"
        guard hours > 0 else { return "\(minutes):\(paddedSeconds)" }
        let paddedMinutes = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        return "\(hours):\(paddedMinutes):\(paddedSeconds)"
    }
}

/// The voice bubble's speed chip (MSGR-5.5-IOS): tapping it cycles 1x → 1.5x → 2x → 1x.
public enum PlaybackSpeed: Equatable, Hashable, Sendable, CaseIterable {
    case normal
    case oneAndAHalf
    case double

    /// The speed after a tap.
    public var next: PlaybackSpeed {
        switch self {
        case .normal: .oneAndAHalf
        case .oneAndAHalf: .double
        case .double: .normal
        }
    }

    /// The chip's text: "1x", "1.5x", "2x".
    public var label: String {
        switch self {
        case .normal: "1x"
        case .oneAndAHalf: "1.5x"
        case .double: "2x"
        }
    }

    /// The player's rate.
    public var rate: Float {
        switch self {
        case .normal: 1
        case .oneAndAHalf: 1.5
        case .double: 2
        }
    }
}
