import Foundation
@testable import MsgrConversationFeature
import XCTest

/// MSGR-34.2-IOS: the day-and-time label at a pinned now (Thursday 2026-12-10 15:00 UTC), en_US_POSIX.
final class ConversationTimeLabelFormatterTests: XCTestCase {
    private static let utc = TimeZone(identifier: "UTC") ?? .gmt

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    private let formatter = ConversationTimeLabelFormatter(
        calendar: calendar,
        timeZone: utc,
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return try XCTUnwrap(Self.calendar.date(from: components))
    }

    private func label(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> String {
        try formatter.label(for: utcDate(year, month, day, hour, minute), now: utcDate(2026, 12, 10, 15, 0))
    }

    func testTheTicketsSixCases() throws {
        XCTAssertEqual(try label(2026, 12, 10, 14, 2), "Today \u{00B7} 14:02")
        XCTAssertEqual(try label(2026, 12, 9, 23, 30), "Yesterday \u{00B7} 23:30")
        XCTAssertEqual(try label(2026, 12, 7, 14, 2), "Monday \u{00B7} 14:02")
        XCTAssertEqual(try label(2026, 12, 4, 14, 2), "Friday \u{00B7} 14:02", "6 days ago")
        XCTAssertEqual(try label(2026, 12, 3, 14, 2), "Thursday, Dec 3 \u{00B7} 14:02", "7 days ago")
        XCTAssertEqual(try label(2025, 12, 6, 14, 2), "Saturday, Dec 6, 2025 \u{00B7} 14:02")
    }

    func testTheSeparatorIsAMiddleDotWithOneSpaceEachSide() throws {
        let text = try label(2026, 12, 10, 14, 2)

        XCTAssertEqual(text.unicodeScalars.filter { $0 == "\u{00B7}" }.count, 1)
        XCTAssertTrue(text.contains(" \u{00B7} "))
    }

    func testAnEarlierTimeThanNowAndAMidnightEdge() throws {
        XCTAssertEqual(try label(2026, 12, 10, 0, 0), "Today \u{00B7} 00:00")
        XCTAssertEqual(try label(2026, 12, 9, 23, 59), "Yesterday \u{00B7} 23:59")
        XCTAssertEqual(try label(2026, 12, 10, 15, 30), "Today \u{00B7} 15:30", "later today is still today")
    }

    func testTheYearIsAddedOnlyForOlderDatesInAnotherYear() throws {
        let january = try utcDate(2026, 1, 2, 9, 0)

        XCTAssertEqual(
            try formatter.label(for: utcDate(2025, 12, 31, 9, 0), now: january),
            "Wednesday \u{00B7} 09:00",
            "2 to 6 days ago names only the weekday, even across a new year"
        )
        XCTAssertEqual(
            try formatter.label(for: utcDate(2025, 12, 20, 9, 0), now: january),
            "Saturday, Dec 20, 2025 \u{00B7} 09:00"
        )
    }

    /// The injected zone, not the process's, decides the calendar day and the clock time.
    func testTheInjectedTimeZoneDecidesTheDayAndTheTime() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var calendar = Self.calendar
        calendar.timeZone = newYork
        let local = ConversationTimeLabelFormatter(
            calendar: calendar,
            timeZone: newYork,
            locale: Locale(identifier: "en_US_POSIX")
        )
        let sent = try utcDate(2026, 12, 10, 2, 30)
        let now = try utcDate(2026, 12, 10, 15, 0)

        XCTAssertEqual(local.label(for: sent, now: now), "Yesterday \u{00B7} 21:30", "the 9th in New York")
        XCTAssertEqual(formatter.label(for: sent, now: now), "Today \u{00B7} 02:30")
    }

    func testTheTimeZoneArgumentOverridesTheCalendarsZone() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let overridden = ConversationTimeLabelFormatter(
            calendar: Self.calendar,
            timeZone: tokyo,
            locale: Locale(identifier: "en_US_POSIX")
        )

        XCTAssertEqual(
            try overridden.label(for: utcDate(2026, 12, 10, 2, 30), now: utcDate(2026, 12, 10, 12, 0)),
            "Today \u{00B7} 11:30"
        )
    }
}
