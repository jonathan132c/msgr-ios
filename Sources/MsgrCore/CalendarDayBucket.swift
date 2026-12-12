import Foundation

/// MSGR-34.2-IOS: how many whole local calendar days ago a date falls, in the four buckets the chat list's time column
/// and the conversation's day-and-time label share, so the cutoffs live once. Counting is by calendar day
/// (`startOfDay` to `startOfDay`), never by 24 h blocks, so a daylight-saving change cannot move a date's bucket.
public enum CalendarDayBucket: Equatable, Sendable {
    /// The same calendar day as `now` (also a date later than `now`).
    case today
    /// The calendar day before `now`.
    case yesterday
    /// Two to six calendar days before `now`: named by its weekday.
    case recentWeekday
    /// Seven or more calendar days before `now`; `sameYear` is whether the date is in `now`'s calendar year.
    case older(sameYear: Bool)

    /// The bucket of `date` relative to `now` in `calendar` (its time zone decides where a day starts).
    public static func bucket(for date: Date, now: Date, calendar: Calendar) -> CalendarDayBucket {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        switch days {
        case ...0:
            return .today
        case 1:
            return .yesterday
        case 2 ... 6:
            return .recentWeekday
        default:
            return .older(sameYear: calendar.component(.year, from: date) == calendar.component(.year, from: now))
        }
    }
}
