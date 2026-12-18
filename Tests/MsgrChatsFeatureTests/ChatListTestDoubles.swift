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

/// A `ContactDiscovering` with a scripted permission and matches; records every prompt and every discovery
/// (MSGR-2.9-IOS).
final class FakeContactDiscovery: ContactDiscovering, @unchecked Sendable {
    private let lock = NSLock()
    private var current: ContactsAccess
    private let afterPrompt: ContactsAccess
    private let found: [DiscoveredContact]
    private let failure: ContactDiscoveryFailure?
    private let verified: Set<String>
    @MainActor var verificationReadError: (@MainActor @Sendable (Int) -> ContactDiscoveryFailure?)?
    private var verificationReads = 0
    private var prompts = 0
    private var runs = 0

    init(
        _ access: ContactsAccess,
        afterPrompt: ContactsAccess = .authorized,
        found: [DiscoveredContact] = [],
        failure: ContactDiscoveryFailure? = nil,
        verified: Set<String> = []
    ) {
        current = access
        self.afterPrompt = afterPrompt
        self.found = found
        self.failure = failure
        self.verified = verified
    }

    var requests: Int {
        lock.withLock { prompts }
    }

    var discoveries: Int {
        lock.withLock { runs }
    }

    var verificationSubscriptions: Int {
        lock.withLock { verificationReads }
    }

    func verifiedContactACIs() async throws -> AsyncThrowingStream<Set<String>, any Error> {
        let read = lock.withLock {
            verificationReads += 1
            return verificationReads
        }
        let error = await verificationReadError?(read)
        return AsyncThrowingStream { continuation in
            continuation.yield(verified)
            continuation.finish(throwing: error)
        }
    }

    /// MSGR-33.7-IOS: the stored "allows screenshots" flags as the store's observation would publish them; nil
    /// publishes nothing.
    var screenshotFlags: AsyncThrowingStream<Set<String>, any Error>?

    func screenshotsAllowedACIs(in _: Set<String>) async throws -> AsyncThrowingStream<Set<String>, any Error> {
        screenshotFlags ?? AsyncThrowingStream { $0.finish() }
    }

    func access() async -> ContactsAccess {
        lock.withLock { current }
    }

    func requestAccess() async -> ContactsAccess {
        lock.withLock {
            prompts += 1
            if current == .notDetermined {
                current = afterPrompt
            }
            return current
        }
    }

    func discover() async throws(ContactDiscoveryFailure) -> [DiscoveredContact] {
        let (failure, found) = lock.withLock {
            runs += 1
            return (self.failure, self.found)
        }
        if let failure {
            throw failure
        }
        return found
    }
}
