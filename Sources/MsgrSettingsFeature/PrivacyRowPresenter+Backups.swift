import Foundation
import MsgrCore

/// The Secure backups row's value (MSGR-9.7-IOS): "On · last backup <relative>" from the server-verified time of the
/// last stored backup (`GET /backups/info`), and only while the stored state is On — the row's state still comes only
/// from the recorded success, never from the server's answer. Pure over an injected reference date, so the copy is
/// pinned by `swift test` on any machine.
public extension PrivacyRowPresenter {
    static func secureBackupsValue(state: BackupState, lastVerified: Date?, now: Date) -> String {
        guard state == .on, let lastVerified else { return state.displayName }
        return "\(state.displayName) · last backup \(relativeTime(lastVerified, now: now))"
    }

    /// "just now" under a minute (and for a time ahead of `now`), "1 minute ago" / "N minutes ago", "1 hour ago" /
    /// "N hours ago", "yesterday" under 48 hours, then "N days ago".
    static func relativeTime(_ date: Date, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<60:
            return "just now"
        case ..<3600:
            return counted(seconds / 60, "minute")
        case ..<86400:
            return counted(seconds / 3600, "hour")
        case ..<(2 * 86400):
            return "yesterday"
        default:
            return counted(seconds / 86400, "day")
        }
    }

    private static func counted(_ value: Int, _ unit: String) -> String {
        value == 1 ? "1 \(unit) ago" : "\(value) \(unit)s ago"
    }
}
