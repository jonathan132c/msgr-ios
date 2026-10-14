import Foundation
import MsgrConversationFeature
import XCTest

/// A `VoiceRecording` whose `start()` suspends until `releaseStart()`, like the live recorder awaiting the microphone
/// permission and audio session. `stop()` returns `voice` only once start completed (the live recorder's slot is nil
/// before that), and `isRunning` reports a started recording that nothing stopped or cancelled.
final class GatedRecorder: VoiceRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    private var running = false
    private var gate: CheckedContinuation<Void, Never>?
    private var waiters: [(condition: ([String]) -> Bool, expectation: XCTestExpectation)] = []
    let startEntered = XCTestExpectation(description: "start() is suspended")
    let voice: RecordedVoice

    init(voice: RecordedVoice) {
        self.voice = voice
    }

    var recorded: [String] {
        lock.withLock { events }
    }

    var isRunning: Bool {
        lock.withLock { running }
    }

    /// Lets the suspended `start()` finish.
    func releaseStart() {
        let gate = lock.withLock {
            defer { self.gate = nil }
            return self.gate
        }
        gate?.resume()
    }

    /// Fulfils `expectation` once the recorded events satisfy `condition`.
    func fulfill(_ expectation: XCTestExpectation, when condition: @escaping ([String]) -> Bool) {
        let holds = lock.withLock {
            if condition(events) {
                return true
            }
            waiters.append((condition, expectation))
            return false
        }
        if holds {
            expectation.fulfill()
        }
    }

    func start() async throws {
        await withCheckedContinuation { continuation in
            lock.withLock { gate = continuation }
            startEntered.fulfill()
        }
        record("start") { $0.running = true }
    }

    func stop() async -> RecordedVoice? {
        var wasRunning = false
        record("stop") {
            wasRunning = $0.running
            $0.running = false
        }
        return wasRunning ? voice : nil
    }

    func cancel() async {
        record("cancel") { $0.running = false }
    }

    func discard(_: RecordedVoice) async {
        record("discard") { _ in }
    }

    private func record(_ event: String, _ update: (GatedRecorder) -> Void) {
        let ready = lock.withLock {
            events.append(event)
            update(self)
            let snapshot = events
            let ready = waiters.filter { $0.condition(snapshot) }
            waiters.removeAll { waiter in ready.contains { $0.expectation === waiter.expectation } }
            return ready.map(\.expectation)
        }
        ready.forEach { $0.fulfill() }
    }
}
