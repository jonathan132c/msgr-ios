import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// A `SafetyNumberVerifying` that records every call and answers from `number` (or throws `loadError`). `onAccept`
/// lets a test apply the accept to a real store, so the model's observed snapshot changes the way the live seam
/// would make it change. `compare` is byte equality with `number.scannable`.
final class RecordingSafetyNumbers: SafetyNumberVerifying, @unchecked Sendable {
    enum Call: Equatable {
        case load
        case compare(Data)
        case setVerified(Bool)
        case accept(conversationID: String)
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var number: SafetyNumber
    private let loadError: (any Error)?
    private let onAccept: @Sendable () throws -> Void
    private var waiters: [(condition: ([Call]) -> Bool, expectation: XCTestExpectation)] = []

    init(number: SafetyNumber, loadError: (any Error)? = nil, onAccept: @escaping @Sendable () throws -> Void = {}) {
        self.number = number
        self.loadError = loadError
        self.onAccept = onAccept
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    /// Fulfils `expectation` as soon as `condition` holds for the recorded calls (now or after a later call).
    func fulfill(_ expectation: XCTestExpectation, when condition: @escaping ([Call]) -> Bool) {
        let holds = lock.withLock {
            if condition(recorded) {
                return true
            }
            waiters.append((condition, expectation))
            return false
        }
        if holds {
            expectation.fulfill()
        }
    }

    func safetyNumber(conversationID _: String) async throws -> SafetyNumber {
        record(.load)
        if let loadError {
            throw loadError
        }
        return lock.withLock { number }
    }

    func compare(scanned: Data, conversationID _: String) async throws -> SafetyNumberComparison {
        record(.compare(scanned))
        return scanned == lock.withLock { number.scannable } ? .match : .mismatch
    }

    func setVerified(_ verified: Bool, conversationID _: String) async throws {
        lock.withLock {
            number = SafetyNumber(digits: number.digits, scannable: number.scannable, isVerified: verified)
        }
        record(.setVerified(verified))
    }

    func acceptSafetyNumberChange(conversationID: String) async throws {
        try onAccept()
        record(.accept(conversationID: conversationID))
    }

    private func record(_ call: Call) {
        let ready = lock.withLock {
            recorded.append(call)
            let calls = recorded
            let ready = waiters.filter { $0.condition(calls) }.map(\.expectation)
            waiters.removeAll { $0.condition(calls) }
            return ready
        }
        ready.forEach { $0.fulfill() }
    }
}
