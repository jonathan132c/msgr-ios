import Foundation
@testable import MsgrAppShell
import XCTest

/// MSGR-9.7-IOS AC1 / AC2's pure schedule rules: the task identifier and request flags, the next request at 03:00
/// local on the following day (in the device's zone, across a DST change), and the run / defer decision on both sides
/// of the 20 h gate and for each blocking path property on its own.
final class BackupScheduleTests: XCTestCase {
    static let utc: Calendar = zoned("UTC")

    static func zoned(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: identifier) else { preconditionFailure("unknown zone \(identifier)") }
        calendar.timeZone = zone
        return calendar
    }

    private static let hour: Int64 = 3_600_000
    private static let now: Int64 = 1_760_000_000_000

    /// `parts` = year, month, day, hour[, minute] in `calendar`'s zone.
    private func date(_ calendar: Calendar, _ parts: Int...) -> Date {
        guard let date = calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts.count > 4 ? parts[4] : 0
        )) else { preconditionFailure("invalid fixture date") }
        return date
    }

    func testTheRequestIsTheProcessingTaskAppMsgrBackupWithNetworkAndWithoutPower() {
        let request = BackupSchedule.request(after: date(Self.utc, 2026, 1, 15, 12), calendar: Self.utc)
        XCTAssertEqual(request.identifier, "app.msgr.backup")
        XCTAssertTrue(request.requiresNetworkConnectivity)
        XCTAssertFalse(request.requiresExternalPower)
    }

    func testTheNextRequestTargets0300LocalOnTheNextDay() {
        let berlin = Self.zoned("Europe/Berlin")
        for (from, expected) in [
            (date(berlin, 2026, 1, 15, 12), date(berlin, 2026, 1, 16, 3)),
            (date(berlin, 2026, 1, 15, 2, 30), date(berlin, 2026, 1, 16, 3)), // before today's 03:00: still tomorrow
            (date(berlin, 2026, 1, 15, 23, 59), date(berlin, 2026, 1, 16, 3)),
            (date(berlin, 2026, 12, 31, 22), date(berlin, 2027, 1, 1, 3)),
        ] {
            let next = BackupSchedule.nextRunDate(after: from, calendar: berlin)
            XCTAssertEqual(next, expected)
            XCTAssertEqual(berlin.component(.hour, from: next), 3)
        }
    }

    func testTheNextRequestStaysAt0300LocalAcrossADaylightSavingChange() {
        let newYork = Self.zoned("America/New_York")
        // 2026-03-08: clocks jump 02:00 → 03:00; 2026-11-01: 02:00 → 01:00.
        for from in [date(newYork, 2026, 3, 7, 12), date(newYork, 2026, 10, 31, 12)] {
            let next = BackupSchedule.nextRunDate(after: from, calendar: newYork)
            XCTAssertEqual(newYork.component(.hour, from: next), 3)
            XCTAssertEqual(newYork.component(.minute, from: next), 0)
            let tomorrow = newYork.date(byAdding: .day, value: 1, to: from) ?? from
            XCTAssertTrue(newYork.isDate(next, inSameDayAs: tomorrow))
        }
    }

    func testOnlyAWifiPathRuns() {
        let old = Self.now - 21 * Self.hour
        XCTAssertEqual(BackupSchedule.decide(path: .wifi, lastSuccess: old, now: Self.now), .run)
        XCTAssertEqual(BackupSchedule.decide(path: .cellular, lastSuccess: old, now: Self.now), .deferForPath)
        XCTAssertEqual(BackupSchedule.decide(path: .constrained, lastSuccess: old, now: Self.now), .deferForPath)
        XCTAssertEqual(BackupSchedule.decide(path: .offline, lastSuccess: old, now: Self.now), .deferForPath)
    }

    func testTheTwentyHourGate() {
        let minute: Int64 = 60000
        let at = { (age: Int64) in BackupSchedule.decide(path: .wifi, lastSuccess: Self.now - age, now: Self.now) }
        XCTAssertEqual(at(20 * Self.hour - minute), .deferRecent, "19 h 59 min old")
        XCTAssertEqual(at(20 * Self.hour), .deferRecent, "exactly 20 h is not older than 20 h")
        XCTAssertEqual(at(20 * Self.hour + minute), .run, "20 h 01 min old")
        XCTAssertEqual(BackupSchedule.decide(path: .wifi, lastSuccess: nil, now: Self.now), .run, "never backed up")
    }
}
