import Foundation

/// The network path a scheduled backup is judged against (filled from `NWPathMonitor` on device, injected in tests).
struct BackupPathStatus: Equatable, Sendable {
    /// The path can reach the network at all.
    var isSatisfied: Bool
    /// Cellular or a personal hotspot (`NWPath.isExpensive`).
    var isExpensive: Bool
    /// Low Data Mode (`NWPath.isConstrained`).
    var isConstrained: Bool

    /// A satisfied, non-expensive, non-constrained path: Wi-Fi (or wired).
    static let wifi = BackupPathStatus(isSatisfied: true, isExpensive: false, isConstrained: false)
    static let cellular = BackupPathStatus(isSatisfied: true, isExpensive: true, isConstrained: false)
    static let constrained = BackupPathStatus(isSatisfied: true, isExpensive: false, isConstrained: true)
    static let offline = BackupPathStatus(isSatisfied: false, isExpensive: false, isConstrained: false)
}

/// The daily secure-backup schedule (MSGR-9.7-IOS), pure so every rule is pinned by `swift test` on macOS: no
/// BackgroundTasks or Network import here (BackupBackgroundTask.swift adapts the OS).
///
/// - The task identifier is `app.msgr.backup`, a `BGProcessingTask` with `requiresNetworkConnectivity = true` and
///   `requiresExternalPower = false`, re-submitted after EVERY run for 03:00 local on the next calendar day.
/// - A run uploads only on a satisfied, non-expensive, non-constrained path (Wi-Fi) and only when the last successful
///   backup is older than 20 hours (or there has not been one); otherwise it is deferred, which is not a failure.
enum BackupSchedule {
    static let taskIdentifier = "app.msgr.backup"
    /// The local hour the next request targets.
    static let targetHour = 3
    /// A backup younger than this is not repeated: 20 h in milliseconds.
    static let minimumAge: Int64 = 20 * 60 * 60 * 1000

    /// What one scheduled run does.
    enum Decision: Equatable, Sendable {
        case run
        /// Cellular, Low Data Mode or no network: nothing is uploaded.
        case deferForPath
        /// The last backup is 20 hours old or younger.
        case deferRecent
    }

    /// The request a run (or the launch) submits.
    struct Request: Equatable, Sendable {
        let identifier: String
        let earliestBeginDate: Date
        let requiresNetworkConnectivity: Bool
        let requiresExternalPower: Bool
    }

    static func decide(path: BackupPathStatus, lastSuccess: Int64?, now: Int64) -> Decision {
        guard path.isSatisfied, !path.isExpensive, !path.isConstrained else { return .deferForPath }
        if let lastSuccess, now - lastSuccess <= minimumAge {
            return .deferRecent
        }
        return .run
    }

    /// 03:00 local on the calendar day after `now`'s. Where a DST change skips 03:00 that night, the next existing
    /// time after it (`.nextTime`).
    static func nextRunDate(after now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(86400)
        let target = DateComponents(hour: targetHour, minute: 0, second: 0)
        return calendar.nextDate(
            after: tomorrow.addingTimeInterval(-1), matching: target, matchingPolicy: .nextTime
        ) ?? tomorrow.addingTimeInterval(TimeInterval(targetHour * 3600))
    }

    /// The processing request for the run after `now`.
    static func request(after now: Date, calendar: Calendar) -> Request {
        Request(
            identifier: taskIdentifier,
            earliestBeginDate: nextRunDate(after: now, calendar: calendar),
            requiresNetworkConnectivity: true,
            requiresExternalPower: false
        )
    }
}
