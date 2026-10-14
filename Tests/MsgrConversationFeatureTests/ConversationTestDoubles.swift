import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// A `ConversationMessaging` that records every call and fulfils an expectation once the recorded calls satisfy it, so
/// a test waits on the call itself (bounded), never on a sleep.
final class RecordingMessaging: ConversationMessaging, @unchecked Sendable {
    enum Call: Hashable {
        case text(body: String, quoteMessageID: String?)
        case viewed
        case typing(TypingAction)
        case resetSecureSession(conversationID: String)
        case reaction(messageID: String, emoji: String, remove: Bool)
        case edit(messageID: String, body: String)
        case pin(messageID: String, unpin: Bool)
        case accept
        case block
        case unblock
        case report
        case setTimer(conversationID: String, seconds: Int)
    }

    /// Thrown by a `sendText` that was told to fail.
    struct SendFailed: Error {}

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var failNextText = false
    private var waiters: [(condition: ([Call]) -> Bool, expectation: XCTestExpectation)] = []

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

    /// Makes the next `sendText` record its call, then throw `SendFailed`.
    func failNextSendText() {
        lock.withLock { failNextText = true }
    }

    func sendText(conversationID _: String, body: String, quoteMessageID: String?) async throws {
        let fails = lock.withLock {
            defer { failNextText = false }
            return failNextText
        }
        record(.text(body: body, quoteMessageID: quoteMessageID))
        if fails {
            throw SendFailed()
        }
    }

    func conversationViewed(conversationID _: String) async throws {
        record(.viewed)
    }

    func sendTyping(_ action: TypingAction, conversationID _: String) async throws {
        record(.typing(action))
    }

    func resetSecureSession(conversationID: String) async throws {
        record(.resetSecureSession(conversationID: conversationID))
    }

    func sendReaction(conversationID _: String, messageID: String, emoji: String, remove: Bool) async throws {
        record(.reaction(messageID: messageID, emoji: emoji, remove: remove))
    }

    func sendEdit(conversationID _: String, messageID: String, body: String) async throws {
        record(.edit(messageID: messageID, body: body))
    }

    func sendPin(conversationID _: String, messageID: String, unpin: Bool) async throws {
        record(.pin(messageID: messageID, unpin: unpin))
    }

    func acceptRequest(conversationID _: String) async throws {
        record(.accept)
    }

    func block(conversationID _: String) async throws {
        record(.block)
    }

    func unblock(conversationID _: String) async throws {
        record(.unblock)
    }

    func report(conversationID _: String) async throws {
        record(.report)
    }

    func setTimer(conversationID: String, seconds: Int) async throws {
        record(.setTimer(conversationID: conversationID, seconds: seconds))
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

/// A clock the test moves by hand.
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

/// A sleeper whose sleeps last until the test releases them: each request is recorded (and signalled) and parked.
/// `cancelAll()` (tearDown) ends every parked sleep with `CancellationError`.
final class ManualSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [(duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = []
    private var waiters: [(duration: Duration, expectation: XCTestExpectation)] = []

    var sleeper: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            try await withCheckedThrowingContinuation { continuation in
                let ready = lock.withLock {
                    parked.append((duration, continuation))
                    let ready = waiters.filter { $0.duration == duration }.map(\.expectation)
                    waiters.removeAll { $0.duration == duration }
                    return ready
                }
                ready.forEach { $0.fulfill() }
            }
        }
    }

    /// Fulfils `expectation` once a sleep of exactly `duration` is parked.
    func fulfill(_ expectation: XCTestExpectation, whenParked duration: Duration) {
        let parkedAlready = lock.withLock {
            if parked.contains(where: { $0.duration == duration }) {
                return true
            }
            waiters.append((duration, expectation))
            return false
        }
        if parkedAlready {
            expectation.fulfill()
        }
    }

    /// Ends every parked sleep of `duration` normally (the time passed).
    func release(_ duration: Duration) {
        let released = lock.withLock {
            let matching = parked.filter { $0.duration == duration }
            parked.removeAll { $0.duration == duration }
            return matching
        }
        released.forEach { $0.continuation.resume() }
    }

    func cancelAll() {
        let all = lock.withLock {
            let all = parked
            parked.removeAll()
            return all
        }
        all.forEach { $0.continuation.resume(throwing: CancellationError()) }
    }
}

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
