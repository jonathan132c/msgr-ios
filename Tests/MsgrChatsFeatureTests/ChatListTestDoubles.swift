import Foundation
import MsgrChatsFeature
import MsgrCore
import Observation

/// A lock-guarded value a `@Sendable` store factory can write from whatever thread it runs on.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    var current: Value {
        lock.withLock { value }
    }

    @discardableResult
    func update<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&value) }
    }
}

/// A sleeper whose sleeps last until the test releases them. Every request is recorded (observably, so a test waits on
/// it with `waitUntil`), and a cancelled sleep ends at once with `CancellationError`, as `Task.sleep` does.
@Observable
@MainActor
final class SleepGate {
    /// Every requested duration, in order.
    private(set) var requested: [Duration] = []
    /// How many sleeps ended by cancellation.
    private(set) var cancelled = 0

    @ObservationIgnored private var parked: [Int: CheckedContinuation<Void, any Error>] = [:]

    nonisolated var sleeper: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            try await park(duration)
        }
    }

    /// Ends every parked sleep normally (the time passed).
    func release() {
        let all = parked.values
        parked.removeAll()
        all.forEach { $0.resume() }
    }

    private func park(_ duration: Duration) async throws {
        let index = requested.count
        requested.append(duration)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                parked[index] = continuation
            }
        } onCancel: {
            // Hops behind this job, so the continuation above is already parked.
            Task { @MainActor in self.cancel(index) }
        }
    }

    private func cancel(_ index: Int) {
        guard let continuation = parked.removeValue(forKey: index) else { return }
        cancelled += 1
        continuation.resume(throwing: CancellationError())
    }
}

/// A `UsernameResolving` that answers one scripted resolution and records every username it was asked for
/// (MSGR-4.9-IOS).
final class FakeUsernameResolver: UsernameResolving, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: UsernameResolution
    private var asked: [Username] = []

    init(_ answer: UsernameResolution) {
        self.answer = answer
    }

    var lookups: [Username] {
        lock.withLock { asked }
    }

    func aci(for username: Username) async -> UsernameResolution {
        lock.withLock { asked.append(username) }
        return answer
    }
}
