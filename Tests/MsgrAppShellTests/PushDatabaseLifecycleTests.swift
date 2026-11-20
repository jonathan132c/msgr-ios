import Foundation
@testable import MsgrAppShell
import MsgrStorage
import XCTest

@MainActor
final class PushDatabaseLifecycleTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    func testSuccessfulEmptyAndFailedDrainsSuspendBeforeEndingTheirTasks() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let envelope = try await fixture.sealedText("protected push")
        try fixture.serve([envelope])
        try fixture.serve([])
        fixture.bob.server.on(VoIPPushFixture.getMessages, .transportFailure)
        let rig = DatabaseLifecycleRig()
        let success = start(fixture, rig: rig)
        let stored = await finish(success)
        XCTAssertEqual(stored, .newData)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.push", "resume", "resolve", "suspend", "end"])
        XCTAssertTrue(try fixture.messages.isProcessed(guid: envelope.guid))

        let empty = await finish(start(fixture, rig: rig))
        XCTAssertEqual(empty, .noData)
        let failed = await finish(start(fixture, rig: rig))
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(rig.events.filter { $0 == "resume" }.count, 3)
        XCTAssertEqual(rig.events.filter { $0 == "suspend" }.count, 3)
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 3)
    }

    func testSecondWakeResumesBeforeResolutionAndDatabaseAccess() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let trace = PushAccessTrace()
        let lifecycle = BackgroundDatabaseLifecycle(
            beginTask: { _, _ in {} },
            suspend: {
                trace.record("suspend")
                MsgrDatabase.suspend()
            },
            resume: {
                trace.record("resume")
                MsgrDatabase.resume()
            }
        )
        for _ in 0 ..< 2 {
            try fixture.serve([])
            let task = Task {
                await PushDatabaseDelivery.drain(lifecycle: lifecycle, presentedRemotely: false, resolve: {
                    trace.record("resolve")
                    // A cold resolution may open stores before constructing a model. This must already be resumed.
                    do {
                        try fixture.bob.database.notifyExternalChanges()
                    } catch {
                        XCTFail("database access during resolution must succeed after resume")
                    }
                    trace.record("databaseAccess")
                    return fixture.delivery
                })
            }
            let result = await finish(task)
            XCTAssertEqual(result, .noData)
        }
        XCTAssertEqual(trace.events, [
            "resume", "resolve", "databaseAccess", "suspend",
            "resume", "resolve", "databaseAccess", "suspend",
        ])
    }

    func testColdWakeBeforeAnySceneResumesEvenWhenNoRegistrationResolves() async {
        let rig = DatabaseLifecycleRig()
        let task = Task {
            await PushDatabaseDelivery.drain(lifecycle: rig.lifecycle, presentedRemotely: false, resolve: {
                rig.events.append("coldResolve")
                return nil
            })
        }
        let result = await finish(task)
        XCTAssertEqual(result, .noData)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.push", "resume", "coldResolve", "suspend", "end"])
    }

    func testVoIPWakeResumesBeforeResolvingAndSuspendsAfterItsPull() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try fixture.serve([])
        let rig = DatabaseLifecycleRig()
        let slot = CallKitBridgeSlot(
            launchState: { .registered(fixture.bob.credential) },
            isCurrent: { _ in true },
            make: { _, reporter in
                rig.events.append("resolve")
                return AppEnvironment.callKitBridge(
                    stack: fixture.stack, reporter: reporter, delivery: { fixture.delivery }
                )
            }
        )
        let router = VoIPPushRouter(
            slot: slot, reporter: fixture.system, delivery: { fixture.delivery }, lifecycle: rig.lifecycle
        )
        slot.reporter = fixture.system
        let parked = hold(fixture)
        var completed = false
        router.incomingPush(isVoIP: true) { completed = true }
        XCTAssertTrue(completed, "CallKit reporting and the PushKit completion remain synchronous")
        await fulfillment(of: [parked], timeout: 30)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.push", "resume", "resolve"])
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        await fulfillment(of: [rig.ended], timeout: 10)
        XCTAssertEqual(rig.events.suffix(2), ["suspend", "end"])
    }

    func testExpiredDrainStopsBeforeSuspendingAndNeverStoresTheHeldPage() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let envelope = try await fixture.sealedText("too late for this wake")
        try fixture.serve([envelope])
        let parked = hold(fixture)
        let rig = DatabaseLifecycleRig()
        let task = start(fixture, rig: rig)
        await fulfillment(of: [parked], timeout: 30)
        rig.expirations[0]()
        await fulfillment(of: [rig.ended], timeout: 5)
        XCTAssertEqual(rig.events.suffix(2), ["suspend", "end"])
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        let result = await finish(task)
        XCTAssertEqual(result, .failed)
        XCTAssertFalse(try fixture.messages.isProcessed(guid: envelope.guid))
        XCTAssertTrue(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").isEmpty)
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 1)
    }

    func testForegroundArrivalDuringADrainNeverSuspendsActiveServices() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try fixture.serve([])
        let parked = hold(fixture)
        let rig = DatabaseLifecycleRig()
        let task = start(fixture, rig: rig)
        await fulfillment(of: [parked], timeout: 30)
        rig.lifecycle.active()
        rig.events.append("foregroundDatabaseAccess")
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        _ = await finish(task)
        XCTAssertFalse(rig.events.contains("suspend"))
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 1)
        XCTAssertEqual(rig.events.suffix(2), ["end", "foregroundDatabaseAccess"])
    }

    func testSceneGraceAndPushOverlapSuspendOnlyWhenTheFinalTaskEnds() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try fixture.serve([])
        let rig = DatabaseLifecycleRig()
        let scene = rig.background()
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        let parked = hold(fixture)
        let push = start(fixture, rig: rig)
        await fulfillment(of: [parked], timeout: 30)
        rig.clock.gate.release()
        let sceneEnded = expectation(description: "scene grace completed while push retains protection")
        Task {
            await scene?.value
            sceneEnded.fulfill()
        }
        await fulfillment(of: [sceneEnded], timeout: 5)
        XCTAssertFalse(rig.events.contains("suspend"))
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        _ = await finish(push)
        XCTAssertEqual(rig.events.suffix(2), ["suspend", "end"])
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 2)
    }

    func testPushExpiryDoesNotCancelTheScenesProtectedGrace() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try fixture.serve([])
        _ = try await fixture.delivery.handlePush()
        let rig = DatabaseLifecycleRig()
        let scene = rig.lifecycle.background(close: { sleep in
            let elapsed = await fixture.delivery.finishBackgroundGrace(sleep: sleep)
            if elapsed {
                rig.events.append("socketStopped")
            }
            return elapsed
        }, stop: { await fixture.delivery.stopBackgroundDelivery() })
        await fulfillment(of: [rig.clock.gate.arrived], timeout: 5)
        let parked = hold(fixture)
        let push = start(fixture, rig: rig)
        await fulfillment(of: [parked], timeout: 30)
        rig.expirations[1]()
        await fulfillment(of: [rig.ended], timeout: 5)
        XCTAssertFalse(rig.events.contains("suspend"), "the scene still holds background protection")
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        _ = await finish(push)
        rig.clock.gate.release()
        let done = expectation(description: "scene grace finishes after push expiry")
        Task {
            await scene?.value
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(rig.events.suffix(3), ["socketStopped", "suspend", "end"])
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 2)
    }

    func testOverlappingWakesRetainProtectionUntilBothComplete() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        try fixture.serve([])
        let rig = DatabaseLifecycleRig()
        let parked = hold(fixture)
        let first = start(fixture, rig: rig)
        await fulfillment(of: [parked], timeout: 30)
        let joined = expectation(description: "second wake resolved while first drain is held")
        let second = Task {
            await PushDatabaseDelivery.drain(lifecycle: rig.lifecycle, presentedRemotely: false, resolve: {
                joined.fulfill()
                return fixture.delivery
            })
        }
        await fulfillment(of: [joined], timeout: 5)
        XCTAssertFalse(rig.events.contains("suspend"))
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        _ = await finish(first)
        _ = await finish(second)
        XCTAssertEqual(rig.events.filter { $0 == "suspend" }.count, 1)
        XCTAssertEqual(rig.events.filter { $0 == "end" }.count, 2)
    }
}

extension PushDatabaseLifecycleTests {
    private func start(
        _ fixture: VoIPPushFixture,
        rig: DatabaseLifecycleRig
    ) -> Task<PushDatabaseDelivery.Result, Never> {
        Task {
            await PushDatabaseDelivery.drain(lifecycle: rig.lifecycle, presentedRemotely: false, resolve: {
                rig.events.append("resolve")
                return fixture.delivery
            })
        }
    }

    private func hold(_ fixture: VoIPPushFixture) -> XCTestExpectation {
        let parked = expectation(description: "push drain reached held GET /messages")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { parked.fulfill() }
        return parked
    }

    private func finish(_ task: Task<PushDatabaseDelivery.Result, Never>) async -> PushDatabaseDelivery.Result? {
        let done = expectation(description: "push returned a terminal fetch result")
        var result: PushDatabaseDelivery.Result?
        Task {
            result = await task.value
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 30)
        return result
    }
}

private final class PushAccessTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var events: [String] {
        lock.withLock { recorded }
    }

    func record(_ event: String) {
        lock.withLock { recorded.append(event) }
    }
}
