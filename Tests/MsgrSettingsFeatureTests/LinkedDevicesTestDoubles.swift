import Foundation
import MsgrCore
@testable import MsgrSettingsFeature

// The Linked devices suites' doubles (MSGR-7.3-IOS, MSGR-11.37-IOS): scripted `GET /devices` answers, a recording
// linker and sleeper, and a hand-moved clock — so no test waits on a real clock or a server.

/// What a scripted `GET /devices` throws.
struct ListingOffline: Error {}

/// Serves `initial` on the first `devices()` and then each of `then` in turn (the last repeating). `failing` fails
/// every read; `failFirst` fails only that many reads before the script starts.
final class ScriptedListing: DeviceListing, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [[LinkedDeviceInfo]]
    private let failing: Bool
    private var failuresLeft: Int

    init(
        _ initial: [LinkedDeviceInfo] = [],
        then: [[LinkedDeviceInfo]] = [],
        failing: Bool = false,
        failFirst: Int = 0
    ) {
        queue = [initial] + then
        self.failing = failing
        failuresLeft = failFirst
    }

    /// How many times `GET /devices` was asked.
    var reads: Int {
        lock.withLock { readCount }
    }

    private var readCount = 0

    func devices() async throws -> [LinkedDeviceInfo] {
        let answer: [LinkedDeviceInfo]? = lock.withLock {
            readCount += 1
            if failing {
                return nil
            }
            if failuresLeft > 0 {
                failuresLeft -= 1
                return nil
            }
            return queue.count > 1 ? queue.removeFirst() : queue[0]
        }
        guard let answer else { throw ListingOffline() }
        return answer
    }

    func unlink(deviceId _: Int) async throws {}
}

/// A wall clock a test moves by hand.
final class ManualNow: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        lock.withLock { current }
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

/// Always serves `devices`, and each read moves `clock` on by `secondsPerRead` (a slow `GET /devices`).
final class SlowListing: DeviceListing, @unchecked Sendable {
    private let lock = NSLock()
    private let devices: [LinkedDeviceInfo]
    private let clock: ManualNow
    private let secondsPerRead: TimeInterval
    private var count = 0

    init(_ devices: [LinkedDeviceInfo], clock: ManualNow, secondsPerRead: TimeInterval) {
        self.devices = devices
        self.clock = clock
        self.secondsPerRead = secondsPerRead
    }

    var reads: Int {
        lock.withLock { count }
    }

    func devices() async throws -> [LinkedDeviceInfo] {
        lock.withLock { count += 1 }
        clock.advance(seconds: secondsPerRead)
        return devices
    }

    func unlink(deviceId _: Int) async throws {}
}

/// Holds each `devices()` until the test answers it; `arrived` runs once a read is waiting.
final class GatedListing: DeviceListing, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<[LinkedDeviceInfo], any Error>?
    private let arrived: @Sendable () -> Void

    init(arrived: @escaping @Sendable () -> Void) {
        self.arrived = arrived
    }

    func devices() async throws -> [LinkedDeviceInfo] {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting = continuation }
            arrived()
        }
    }

    /// Answers the waiting read with `result`.
    func answer(_ result: Result<[LinkedDeviceInfo], any Error>) {
        let continuation = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: result)
    }

    func unlink(deviceId _: Int) async throws {}
}

/// A fixed list whose unlink is the real `ClientDeviceList` (so the DELETE is a request the stub records).
struct DeleteThroughClient: DeviceListing {
    let devices: [LinkedDeviceInfo]
    let client: ClientDeviceList

    func devices() async throws -> [LinkedDeviceInfo] {
        devices
    }

    func unlink(deviceId: Int) async throws {
        try await client.unlink(deviceId: deviceId)
    }
}

/// Records each payload it was asked to link; fails with `failure` when set.
final class ScriptedLinking: DeviceLinking, @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [LinkingQRPayload] = []
    private let failure: DeviceLinkError?

    init(failure: DeviceLinkError? = nil) {
        self.failure = failure
    }

    var linked: [LinkingQRPayload] {
        lock.withLock { payloads }
    }

    func link(_ payload: LinkingQRPayload) async throws(DeviceLinkError) {
        lock.withLock { payloads.append(payload) }
        if let failure {
            throw failure
        }
    }
}

/// MSGR-7.6-IOS: records every history decision it was asked to carry out; fails with `failure` when set.
final class RecordingHistory: HistoryTransferring, @unchecked Sendable {
    struct Call: Equatable {
        let choice: HistoryTransferChoice
        let deviceId: Int
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let failure: HistoryTransferError?

    init(failure: HistoryTransferError? = nil) {
        self.failure = failure
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    func complete(_ choice: HistoryTransferChoice, deviceId: Int) async throws(HistoryTransferError) {
        lock.withLock { recorded.append(Call(choice: choice, deviceId: deviceId)) }
        if let failure {
            throw failure
        }
    }
}

/// MSGR-7.6-IOS: holds each history decision until the test releases it; `arrived` runs once one is waiting.
final class GatedHistory: HistoryTransferring, @unchecked Sendable {
    private let lock = NSLock()
    private var held: CheckedContinuation<Void, Never>?
    private let arrived: @Sendable () -> Void

    init(arrived: @escaping @Sendable () -> Void) {
        self.arrived = arrived
    }

    func complete(_: HistoryTransferChoice, deviceId _: Int) async throws(HistoryTransferError) {
        await withCheckedContinuation { continuation in
            lock.withLock { held = continuation }
            arrived()
        }
    }

    /// Lets the waiting decision finish successfully.
    func release() {
        let continuation = lock.withLock {
            defer { held = nil }
            return held
        }
        continuation?.resume()
    }
}

/// The counts `onCountChanged` reported, in order.
@MainActor
final class CountRecorder {
    var values: [Int] = []
}

/// Records every requested wait and returns at once.
final class RecordingSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var durations: [Duration] = []

    var slept: [Duration] {
        lock.withLock { durations }
    }

    func sleep(_ duration: Duration) async throws {
        lock.withLock { durations.append(duration) }
    }
}
