import Foundation

/// Tier activation and an upload cannot change the confirmed provider beneath each other, even across open screens.
enum BackupOperationOwnership {
    private final class Ownership: @unchecked Sendable {
        let lock = NSLock()
        var active = false
    }

    private static let ownership = Ownership()

    static func acquire() -> Bool {
        ownership.lock.withLock {
            guard !ownership.active else { return false }
            ownership.active = true
            return true
        }
    }

    static func release() {
        ownership.lock.withLock { ownership.active = false }
    }
}
