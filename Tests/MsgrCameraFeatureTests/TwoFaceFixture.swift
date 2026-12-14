import Foundation
import XCTest

/// MSGR-31.8-IOS: the committed two-face photo (Tests/Fixtures/two-faces.jpg, provenance in docs/third-party.md) that
/// macOS Vision detects as exactly two faces. Read through `#filePath`, like the repo's other committed fixtures.
enum TwoFaceFixture {
    static func data(file: StaticString = #filePath) throws -> Data {
        let url = URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/two-faces.jpg")
        return try Data(contentsOf: url)
    }
}

/// A detector the test holds shut until it opens it: the effect's own signal, never a sleep.
final class DetectionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock { () -> Bool in
                if isOpen {
                    return true
                }
                waiter = continuation
                return false
            }
            if resume {
                continuation.resume()
            }
        }
    }

    func open() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isOpen = true
            defer { waiter = nil }
            return waiter
        }
        pending?.resume()
    }
}

/// Counts the calls a scripted detector receives.
final class DetectionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int {
        lock.withLock { calls }
    }

    func record() {
        lock.withLock { calls += 1 }
    }
}
