import Foundation
import MsgrConversationFeature
import XCTest

/// A sleeper whose sleeps last until the test releases them: each request is recorded (and signalled) and parked.
/// `cancelAll()` (tearDown) ends every parked sleep with `CancellationError`. (Moved out of
/// ConversationTestDoubles.swift by MSGR-5.13-IOS, for its length limit.) MSGR-4.17-IOS: a sleeping task's
/// cancellation is recorded and signalled too (`fulfill(_:whenCancelled:)`); the cancelled sleep stays parked, as
/// before.
final class ManualSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [(duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = []
    /// A test waiting for `count` parked sleeps of `duration`.
    private struct ParkWaiter {
        let duration: Duration
        let count: Int
        let expectation: XCTestExpectation
    }

    private var waiters: [ParkWaiter] = []
    private var cancelled: [Duration] = []
    private var cancelWaiters: [(duration: Duration, expectation: XCTestExpectation)] = []

    var sleeper: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let ready = lock.withLock {
                        parked.append((duration, continuation))
                        let count = parked.filter { $0.duration == duration }.count
                        let ready = waiters.filter { $0.duration == duration && $0.count <= count }.map(\.expectation)
                        waiters.removeAll { $0.duration == duration && $0.count <= count }
                        return ready
                    }
                    ready.forEach { $0.fulfill() }
                }
            } onCancel: {
                noteCancelled(duration)
            }
        }
    }

    /// How many sleeps of exactly `duration` are parked now (cancelled ones included, until released).
    func parkedCount(_ duration: Duration) -> Int {
        lock.withLock { parked.filter { $0.duration == duration }.count }
    }

    /// Fulfils `expectation` once the task sleeping for exactly `duration` is cancelled.
    func fulfill(_ expectation: XCTestExpectation, whenCancelled duration: Duration) {
        let cancelledAlready = lock.withLock {
            if cancelled.contains(duration) {
                return true
            }
            cancelWaiters.append((duration, expectation))
            return false
        }
        if cancelledAlready {
            expectation.fulfill()
        }
    }

    private func noteCancelled(_ duration: Duration) {
        let ready = lock.withLock {
            cancelled.append(duration)
            let ready = cancelWaiters.filter { $0.duration == duration }.map(\.expectation)
            cancelWaiters.removeAll { $0.duration == duration }
            return ready
        }
        ready.forEach { $0.fulfill() }
    }

    /// Fulfils `expectation` once `count` sleeps of exactly `duration` are parked (one unless specified).
    func fulfill(_ expectation: XCTestExpectation, whenParked duration: Duration, count: Int = 1) {
        let parkedAlready = lock.withLock {
            if parked.filter({ $0.duration == duration }).count >= count {
                return true
            }
            waiters.append(ParkWaiter(duration: duration, count: count, expectation: expectation))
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

/// A `VoiceRecording` that "records" `voice` and reports what happened to it.
final class FakeRecorder: VoiceRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    let voice: RecordedVoice?

    init(voice: RecordedVoice?) {
        self.voice = voice
    }

    var recorded: [String] {
        lock.withLock { events }
    }

    func start() async throws {
        lock.withLock { events.append("start") }
    }

    func stop() async -> RecordedVoice? {
        lock.withLock { events.append("stop") }
        return voice
    }

    func cancel() async {
        lock.withLock { events.append("cancel") }
    }

    func discard(_: RecordedVoice) async {
        lock.withLock { events.append("discard") }
    }
}
