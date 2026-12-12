import Foundation
import MsgrCore
import XCTest

/// MSGR-34.2-IOS: the calendar-day buckets the chat list's time column and the conversation's day-and-time label share.
/// Pinned at Thursday 2026-12-10 15:00 UTC.
final class CalendarDayBucketTests: XCTestCase {
    private static func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        return calendar
    }

    private func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, zone: String = "UTC"
    ) throws -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return try XCTUnwrap(Self.calendar(zone).date(from: components))
    }

    private func bucket(_ sent: Date, now: Date, zone: String = "UTC") -> CalendarDayBucket {
        CalendarDayBucket.bucket(for: sent, now: now, calendar: Self.calendar(zone))
    }

    func testTodayYesterdayAndTheWeekdayEdges() throws {
        let now = try date(2026, 12, 10, 15)

        XCTAssertEqual(try bucket(date(2026, 12, 10, 14, 2), now: now), .today)
        XCTAssertEqual(try bucket(date(2026, 12, 10, 0, 0), now: now), .today, "midnight starts today")
        XCTAssertEqual(try bucket(date(2026, 12, 9, 23, 59), now: now), .yesterday, "one minute before midnight")
        XCTAssertEqual(try bucket(date(2026, 12, 8, 14, 2), now: now), .recentWeekday, "2 days")
        XCTAssertEqual(try bucket(date(2026, 12, 4, 0, 0), now: now), .recentWeekday, "6 days, from midnight")
        XCTAssertEqual(try bucket(date(2026, 12, 3, 23, 59), now: now), .older(sameYear: true), "7 days")
    }

    func testADateAfterNowIsToday() throws {
        let now = try date(2026, 12, 10, 15)

        XCTAssertEqual(try bucket(date(2026, 12, 10, 23, 0), now: now), .today)
        XCTAssertEqual(try bucket(date(2026, 12, 12, 9, 0), now: now), .today, "clock skew never reads as the past")
    }

    func testTheYearFlagComparesTheCalendarYears() throws {
        let now = try date(2026, 1, 3, 15)

        XCTAssertEqual(
            try bucket(date(2025, 12, 31, 9, 0), now: now),
            .recentWeekday,
            "a recent date keeps its weekday"
        )
        XCTAssertEqual(try bucket(date(2025, 12, 6, 14, 2), now: now), .older(sameYear: false))
        XCTAssertEqual(try bucket(date(2026, 1, 3, 9, 0), now: date(2026, 12, 10)), .older(sameYear: true))
    }

    /// The calendar's time zone decides where a day starts: the same instant is yesterday in one zone and today in
    /// another.
    func testTheCalendarTimeZoneDecidesTheDay() throws {
        let sent = try date(2026, 12, 9, 23, 30, zone: "UTC")
        let now = try date(2026, 12, 10, 12, zone: "UTC")

        XCTAssertEqual(bucket(sent, now: now, zone: "UTC"), .yesterday)
        XCTAssertEqual(bucket(sent, now: now, zone: "Asia/Tokyo"), .today, "08:30 and 21:00 on the 10th in Tokyo")
    }

    /// Whole calendar days, not 24 h blocks: the day a clock changes is 23 or 25 h long and still counts as one day.
    func testADaylightSavingChangeDoesNotMoveABucket() throws {
        let zone = "Europe/Berlin"
        let spring = try date(2026, 3, 29, 12, zone: zone)
        let beforeSpring = try date(2026, 3, 28, 12, zone: zone)
        let autumn = try date(2026, 10, 25, 12, zone: zone)
        let beforeAutumn = try date(2026, 10, 24, 12, zone: zone)

        XCTAssertEqual(bucket(beforeSpring, now: spring, zone: zone), .yesterday)
        XCTAssertEqual(bucket(beforeAutumn, now: autumn, zone: zone), .yesterday)
        XCTAssertEqual(try bucket(date(2026, 3, 22, 12, zone: zone), now: spring, zone: zone), .older(sameYear: true))
        XCTAssertEqual(try bucket(date(2026, 3, 23, 12, zone: zone), now: spring, zone: zone), .recentWeekday)
    }
}
