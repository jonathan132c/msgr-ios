import Foundation

/// A clock the test moves by hand. (Moved out of ConversationTestDoubles.swift to keep that file within the length
/// limit.)
final class TestNow: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}
