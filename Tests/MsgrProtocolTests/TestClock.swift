import Foundation

/// A clock a test moves by hand. The ONE copy for every test target that needs it: MsgrAppShellTests compiles this
/// same file through its `TestClock.swift` symlink (MSGR-11.25-IOS folded the app shell's duplicate ManualClock into
/// it), since a SwiftPM test target cannot depend on another, and a shared helper library target outside Sources/ is
/// refused by the CI coverage gate (scripts/ci/coverage.py). Keep it Foundation-only so both targets build it.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    var milliseconds: Int64 {
        Int64(now.timeIntervalSince1970 * 1000)
    }

    func advance(hours: Double) {
        advance(seconds: hours * 3600)
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}
