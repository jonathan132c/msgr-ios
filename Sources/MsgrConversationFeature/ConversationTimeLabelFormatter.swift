import Foundation
import MsgrCore

/// MSGR-34.2-IOS: the day-and-time label above a message that follows a long pause, in local calendar days and
/// 24-hour time: "Today · 14:02", "Yesterday · 23:30", "Monday · 14:02" (2 to 6 days ago), "Thursday, Dec 3 · 14:02"
/// (7 or more), with the year ("Saturday, Dec 6, 2025 · 14:02") when that date is not in `now`'s year. The calendar,
/// time zone, locale and `now` are all injected, so a test pins every one.
///
/// `@unchecked Sendable` because nothing mutates a formatter after `init` and `DateFormatter.string(from:)` is
/// thread-safe. Every stored property is an immutable `let`.
final class ConversationTimeLabelFormatter: @unchecked Sendable {
    /// The separator between the day and the time: U+00B7 with a space on each side.
    static let separator = " \u{00B7} "

    private let calendar: Calendar
    private let time: DateFormatter
    private let weekday: DateFormatter
    private let monthDay: DateFormatter
    private let monthDayYear: DateFormatter

    /// `timeZone` defaults to the calendar's.
    init(calendar: Calendar, timeZone: TimeZone? = nil, locale: Locale) {
        var calendar = calendar
        calendar.timeZone = timeZone ?? calendar.timeZone
        self.calendar = calendar
        time = Self.formatter("HH:mm", calendar: calendar, locale: locale)
        weekday = Self.formatter("EEEE", calendar: calendar, locale: locale)
        monthDay = Self.formatter("EEEE, MMM d", calendar: calendar, locale: locale)
        monthDayYear = Self.formatter("EEEE, MMM d, y", calendar: calendar, locale: locale)
    }

    /// The label for a message sent at `sentAt`, read at `now`.
    func label(for sentAt: Date, now: Date) -> String {
        let day: String = switch CalendarDayBucket.bucket(for: sentAt, now: now, calendar: calendar) {
        case .today:
            "Today"
        case .yesterday:
            "Yesterday"
        case .recentWeekday:
            weekday.string(from: sentAt)
        case .older(sameYear: true):
            monthDay.string(from: sentAt)
        case .older(sameYear: false):
            monthDayYear.string(from: sentAt)
        }
        return day + Self.separator + time.string(from: sentAt)
    }

    private static func formatter(_ pattern: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter
    }
}
