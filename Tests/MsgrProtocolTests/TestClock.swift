import Foundation

/// A clock a test moves by hand. MsgrAppShellTests keeps an identical copy (MSGR-11.25-IOS folded the app shell's
/// duplicate ManualClock into it): a SwiftPM test target cannot depend on another, a shared helper library target
/// outside Sources/ is refused by the CI coverage gate, and a symlink makes both targets report the same resolved file
/// so scripts/ci/coverage.py fails with "Duplicate coverage filename". Keep the two copies Foundation-only and in sync.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    /// Starts at an integer millisecond epoch (the story clock's unit, MSGR-11.173-IOS).
    convenience init(milliseconds: Int64) {
        self.init(Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }

    /// Rounded, so a clock started or moved in whole milliseconds reads back exactly what it was given.
    var milliseconds: Int64 {
        Int64((now.timeIntervalSince1970 * 1000).rounded())
    }

    func advance(milliseconds: Int64) {
        advance(seconds: Double(milliseconds) / 1000)
    }

    func advance(hours: Double) {
        advance(seconds: hours * 3600)
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}
