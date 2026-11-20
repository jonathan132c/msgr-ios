import Foundation
import MsgrAPI
@testable import MsgrAppShell
import XCTest

@MainActor
final class BackgroundDatabaseLifecycleTests: XCTestCase {
    func testRepeatedBackgroundBeginsOneTask() async {
        let rig = DatabaseLifecycleRig()
        let task = rig.background()
        _ = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.scene"])
        rig.clock.gate.release()
        await finish(task)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.scene", "socketStopped", "suspend", "end"])
    }

    func testGraceClosesSocketThenSuspendsBeforeEndingTask() async {
        let rig = DatabaseLifecycleRig()
        let stopped = LifecycleGate("socket.stop is still pending")
        let task = rig.lifecycle.background(close: { sleep in
            try? await sleep(.seconds(10))
            await stopped.wait()
            rig.events.append("socketStopped")
            return true
        }, stop: {})
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        rig.clock.gate.release()
        await fulfillment(of: [stopped.arrived], timeout: 5)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.scene"])
        stopped.release()
        await finish(task)
        XCTAssertEqual(rig.events.suffix(3), ["socketStopped", "suspend", "end"])
    }

    func testTaskExpirySuspendsBeforeEndingTask() async {
        let rig = DatabaseLifecycleRig()
        let task = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        rig.expirations[0]()
        await fulfillment(of: [rig.ended], timeout: 5)
        XCTAssertEqual(rig.events.suffix(3), ["stop", "suspend", "end"])
        rig.clock.gate.release()
        await finish(task)
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 1)
    }

    func testActiveBeforeGraceResumesAndEndsWithoutSuspending() async {
        let rig = DatabaseLifecycleRig()
        let task = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        rig.lifecycle.active()
        rig.clock.gate.release()
        await finish(task)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.scene", "resume", "end"])
    }

    func testTwoBackgroundActiveCyclesBeginAndEndExactlyTwice() async {
        let rig = DatabaseLifecycleRig()
        let first = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        rig.clock.gate.release()
        await finish(first)
        rig.lifecycle.active()
        rig.lifecycle.active()
        rig.clock.gate = LifecycleGate("second grace timer armed")
        let second = rig.background()
        _ = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        rig.lifecycle.active()
        rig.clock.gate.release()
        await finish(second)
        XCTAssertEqual(rig.events.filter { $0.hasPrefix("begin:") }.count, 2)
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 2)
        XCTAssertEqual(rig.events.filter { $0 == "suspend" }.count, 1)
    }

    /// Drives ShellView's `activateServices()` entry (`activate(services:)`): the services only append to the log, so
    /// "resume" first proves the production path resumes storage before any of them runs, on every cycle.
    func testResumePrecedesEveryServiceDatabaseAccess() async {
        let rig = DatabaseLifecycleRig()
        let services = ["appLock", "preKeys", "delivery", "expiry"]
        for _ in 0 ..< 2 {
            let before = rig.events.count
            rig.lifecycle.activate(services: services.map { name in { rig.events.append(name) } })
            XCTAssertEqual(Array(rig.events.dropFirst(before)), ["resume"] + services)
            let task = rig.background()
            await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
            rig.clock.gate.release()
            await finish(task)
            rig.clock.gate = LifecycleGate("next timer armed")
        }
        rig.lifecycle.active()
    }

    func testStaleGraceOrExpiryCannotSuspendANewerForeground() async {
        let rig = DatabaseLifecycleRig()
        let first = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        let oldExpiry = rig.expirations[0]
        rig.lifecycle.active()
        oldExpiry()
        rig.clock.gate.release()
        await finish(first)
        XCTAssertFalse(rig.events.contains("suspend"))
        XCTAssertFalse(rig.events.contains("stop"))
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 1)
    }

    func testRegistrationCompletesInBackgroundDefersServicesAndPreservesOutstandingLeases() async throws {
        let rig = DatabaseLifecycleRig()
        let registration = RegistrationInstallation()
        let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "test")
        var installed: [DeviceCredential] = []
        let install: (DeviceCredential) -> Void = {
            rig.events.append("serviceDatabaseAccess")
            installed.append($0)
        }
        let scene = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        let wake = try XCTUnwrap(rig.lifecycle.beginWake(stop: {}))
        let protectedEvents = rig.events

        // This is the asynchronous RegistrationRootView completion, after the scene has backgrounded.
        registration.complete(credential)
        registration.installIfActive(false, lifecycle: rig.lifecycle, install: install)
        XCTAssertEqual(rig.events, protectedEvents, "completion must neither resume nor relinquish existing protection")
        XCTAssertFalse(rig.lifecycle.isForeground)
        XCTAssertTrue(installed.isEmpty)

        rig.clock.gate.release()
        await finish(scene)
        XCTAssertFalse(rig.events.contains("suspend"), "the push still owns background time")
        rig.lifecycle.finish(wake)
        XCTAssertEqual(rig.events.suffix(2), ["suspend", "end"])
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 2)
        registration.installIfActive(false, lifecycle: rig.lifecycle, install: install)
        XCTAssertTrue(installed.isEmpty, "services must also stay deferred after background protection expires")

        rig.lifecycle.active()
        registration.installIfActive(true, lifecycle: rig.lifecycle, install: install)
        registration.installIfActive(true, lifecycle: rig.lifecycle, install: install)
        XCTAssertEqual(installed, [credential])
        XCTAssertEqual(rig.events.suffix(2), ["resume", "serviceDatabaseAccess"])
        XCTAssertTrue(rig.lifecycle.isForeground)
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 2)
    }

    func testRegistrationCompletingInAnActiveSceneResumesBeforeInstallingOnce() {
        let rig = DatabaseLifecycleRig()
        let registration = RegistrationInstallation()
        let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: 1, password: "test")
        registration.complete(credential)
        let install: (DeviceCredential) -> Void = {
            XCTAssertEqual($0, credential)
            rig.events.append("serviceDatabaseAccess")
        }
        registration.installIfActive(true, lifecycle: rig.lifecycle, install: install)
        registration.installIfActive(true, lifecycle: rig.lifecycle, install: install)
        XCTAssertEqual(rig.events, ["resume", "serviceDatabaseAccess"])
    }

    func testDeniedBackgroundTimeSuspendsAndDoesNotStartGrace() async {
        let suspended = expectation(description: "failed task acquisition suspended storage")
        let stopped = expectation(description: "failed task acquisition stopped delivery")
        let lifecycle = BackgroundDatabaseLifecycle(
            beginTask: { _, _ in nil }, suspend: { suspended.fulfill() }, resume: {}
        )
        let task = lifecycle.background(close: { _ in
            XCTFail("no delivery work without background protection")
            return true
        }, stop: { stopped.fulfill() })
        XCTAssertNil(task)
        await fulfillment(of: [suspended, stopped], timeout: 5)
    }

    private func finish(_ task: Task<Void, Never>?) async {
        let done = expectation(description: "background grace reached its terminal result")
        Task {
            await task?.value
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
    }
}

/// A manually released clock/operation. It deliberately ignores cancellation to exercise stale completions.
final class LifecycleGate: @unchecked Sendable {
    let arrived: XCTestExpectation
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    init(_ description: String) {
        arrived = XCTestExpectation(description: description)
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadyReleased = lock.withLock {
                if released {
                    return true
                }
                self.continuation = continuation
                return false
            }
            if alreadyReleased {
                continuation.resume()
            }
            arrived.fulfill()
        }
    }

    func release() {
        let pending = lock.withLock {
            released = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}

final class LifecycleClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = LifecycleGate("grace timer armed")
    var gate: LifecycleGate {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func sleep(_ duration: Duration) async {
        XCTAssertEqual(duration, .seconds(10))
        await gate.wait()
    }
}

@MainActor
final class DatabaseLifecycleRig {
    var events: [String] = []
    var expirations: [@MainActor () -> Void] = []
    let clock = LifecycleClock()
    let ended = XCTestExpectation(description: "background task ended")
    lazy var lifecycle = BackgroundDatabaseLifecycle(
        beginTask: { [unowned self] name, expiry in
            events.append("begin:\(name)")
            expirations.append(expiry)
            return { [unowned self] in
                events.append("end")
                ended.fulfill()
            }
        },
        sleep: { [clock] duration in await clock.sleep(duration) },
        suspend: { [unowned self] in events.append("suspend") },
        resume: { [unowned self] in events.append("resume") }
    )

    init() {
        ended.assertForOverFulfill = false
    }

    func background() -> Task<Void, Never>? {
        lifecycle.background(close: { [unowned self] sleep in
            try? await sleep(.seconds(10))
            guard !Task.isCancelled else { return false }
            events.append("socketStopped")
            return true
        }, stop: { [unowned self] in events.append("stop") })
    }
}
