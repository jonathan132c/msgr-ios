import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrStorage
import XCTest

/// A real encrypted offer must remain answerable/declinable after the VoIP pull suspended its database.
@MainActor
final class CallActionDatabaseLifecycleTests: XCTestCase {
    override func tearDown() {
        MsgrDatabase.resume()
    }

    func testBackgroundAnswerAndEndAfterVoIPPullResumeAndProtectTheirSignalWrites() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }

        try await perform(.answer(call.uuid), call: call)
        let session = await call.fixture.coordinator.activeSession
        let phase = await call.fixture.coordinator.activePhase
        XCTAssertEqual(session?.callId, call.callId)
        XCTAssertEqual(phase, .connecting, "a suspended Signal write must not turn Answer into a failed call")
        XCTAssertEqual(call.fixture.peers.connections, 1)

        try await perform(.end(call.uuid), call: call)
        let ended = await call.fixture.coordinator.activeSession
        XCTAssertNil(ended)
        XCTAssertEqual(call.rig.events.filter { $0 == "suspend" }.count, 3)
        XCTAssertEqual(call.rig.events.filter { $0 == "end" }.count, 5)
        XCTAssertFalse(call.rig.lifecycle.isForeground)
        MsgrDatabase.resume()
        await call.fixture.coordinator.shutdown()
    }

    func testBackgroundDeclineAfterVoIPPullResumesAndSubmitsItsEncryptedHangup() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }

        try await perform(.end(call.uuid), call: call)
        let session = await call.fixture.coordinator.activeSession
        XCTAssertNil(session)
        XCTAssertEqual(call.fixture.peers.connections, 0, "declining must not start media")
        XCTAssertEqual(call.rig.events.filter { $0 == "suspend" }.count, 2)
        XCTAssertEqual(call.rig.events.filter { $0 == "end" }.count, 3)
        XCTAssertFalse(call.rig.lifecycle.isForeground)
        MsgrDatabase.resume()
        await call.fixture.coordinator.shutdown()
    }

    func testForegroundDuringAnswerInvalidatesExpiryAndNeverSuspendsActiveServices() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }

        try await perform(.answer(call.uuid), call: call, foregroundDuringSend: true)
        XCTAssertTrue(call.rig.lifecycle.isForeground)
        XCTAssertEqual(call.rig.events.filter { $0 == "suspend" }.count, 1, "only the earlier push may suspend")
        XCTAssertEqual(call.rig.events.filter { $0 == "end" }.count, 3)
        XCTAssertNoThrow(try call.fixture.bob.database.notifyExternalChanges())
        await call.fixture.coordinator.shutdown()
    }

    func testActionExpirySuspendsBeforeEndingAndLateCompletionCannotEndTwice() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }
        let route = "PUT /v1/messages/\(call.fixture.aliceAci)"
        let sending = expectation(description: "answer committed its Signal update and reached the held relay")
        call.fixture.bob.server.hold(route) { sending.fulfill() }
        defer { call.fixture.bob.server.release(route) }
        XCTAssertTrue(call.bridge.perform(.answer(call.uuid)))
        await fulfillment(of: [sending], timeout: 10)
        let expiry = try XCTUnwrap(call.rig.expirations.dropFirst().first)
        let ended = try XCTUnwrap(call.rig.endings.dropFirst().first)
        expiry()
        await fulfillment(of: [ended], timeout: 5)
        await settle(call.bridge)
        XCTAssertEqual(call.rig.events.suffix(2), ["suspend", "end"])
        XCTAssertThrowsError(try call.fixture.bob.database.notifyExternalChanges())
        call.fixture.bob.server.release(route)
        await settle(call.bridge)
        XCTAssertEqual(call.rig.events.filter { $0 == "end" }.count, 3)
        XCTAssertFalse(call.rig.lifecycle.isForeground)
        MsgrDatabase.resume()
        await call.fixture.coordinator.shutdown()
    }

    func testLateICEAfterBackgroundAnswerAndConnectionResumesAndSubmitsEncryptedCandidates() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }
        try await perform(.answer(call.uuid), call: call)

        // The answer and all its leases have finished. Gathering continues on the peer event task.
        try await trickleCandidate(1, call: call)
        await connect(call)
        try await trickleCandidate(2, call: call)

        let phase = await call.fixture.coordinator.activePhase
        XCTAssertEqual(phase, .connected)
        XCTAssertEqual(call.fixture.peers.connections, 1)
        XCTAssertEqual(call.rig.events.filter { $0 == "begin:msgr.call.signaling" }.count, 3)
        XCTAssertEqual(call.rig.events.filter { $0 == "suspend" }.count, 4)
        try await perform(.end(call.uuid), call: call)
        MsgrDatabase.resume()
        await call.fixture.coordinator.shutdown()
    }

    func testForegroundDuringLateICEInvalidatesExpiryAndKeepsStorageResumed() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }
        try await perform(.answer(call.uuid), call: call)

        try await trickleCandidate(1, call: call, foregroundDuringSend: true)
        await connect(call)
        XCTAssertTrue(call.rig.lifecycle.isForeground)
        XCTAssertEqual(call.rig.events.filter { $0 == "suspend" }.count, 2)
        XCTAssertNoThrow(try call.fixture.bob.database.notifyExternalChanges())
        await call.fixture.coordinator.shutdown()
    }

    func testLateICEExpirySuspendsBeforeEndingAndLateCompletionCannotEndTwice() async throws {
        let call = try await ringingCall()
        defer { call.fixture.bob.remove() }
        try await perform(.answer(call.uuid), call: call)
        let route = "PUT /v1/messages/\(call.fixture.aliceAci)"
        let sending = expectation(description: "late ICE reached the held relay before its lease expires")
        call.fixture.bob.server.hold(route) { sending.fulfill() }
        defer { call.fixture.bob.server.release(route) }
        call.fixture.peers.emit(.localCandidate(candidate(1)))
        await fulfillment(of: [sending], timeout: 10)
        let expiry = try XCTUnwrap(call.rig.expirations.last)
        let ended = try XCTUnwrap(call.rig.endings.last)
        let endedBefore = call.rig.events.filter { $0 == "end" }.count
        expiry()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(call.rig.events.suffix(2), ["suspend", "end"])
        XCTAssertThrowsError(try call.fixture.bob.database.notifyExternalChanges())

        call.fixture.bob.server.release(route)
        // A subsequent peer event is consumed only after the expired send returns.
        await connect(call)
        expiry()
        XCTAssertEqual(call.rig.events.filter { $0 == "end" }.count, endedBefore + 1)
        XCTAssertThrowsError(try call.fixture.bob.database.notifyExternalChanges())
        MsgrDatabase.resume()
        await call.fixture.coordinator.shutdown()
    }
}

extension CallActionDatabaseLifecycleTests {
    private func candidate(_ index: Int) -> CallContent.Candidate {
        CallContent.Candidate(
            candidate: "candidate:\(index) 1 udp 41885439 203.0.113.7 3478 typ relay",
            sdpMLineIndex: 0,
            sdpMid: "0"
        )
    }

    private func trickleCandidate(
        _ index: Int,
        call: SuspendedIncomingCall,
        foregroundDuringSend: Bool = false
    ) async throws {
        let route = "PUT /v1/messages/\(call.fixture.aliceAci)"
        let submittedBefore = call.fixture.bob.server.requests(route).count
        let eventsBefore = call.rig.events.count
        let tasksBefore = call.rig.endings.count
        let sending = expectation(description: "late ICE committed its Signal write and reached the held relay")
        call.fixture.bob.server.hold(route) { sending.fulfill() }
        defer { call.fixture.bob.server.release(route) }
        call.fixture.peers.emit(.localCandidate(candidate(index)))
        await fulfillment(of: [sending], timeout: 10)
        XCTAssertEqual(Array(call.rig.events.dropFirst(eventsBefore)), ["begin:msgr.call.signaling", "resume"])
        XCTAssertNoThrow(try call.fixture.bob.database.notifyExternalChanges())
        let ended = try XCTUnwrap(call.rig.endings.dropFirst(tasksBefore).first)
        if foregroundDuringSend {
            let expiry = try XCTUnwrap(call.rig.expirations.last)
            call.rig.lifecycle.active()
            expiry()
        }
        call.fixture.bob.server.release(route)
        await fulfillment(of: [ended], timeout: 10)
        XCTAssertEqual(call.fixture.bob.server.requests(route).count, submittedBefore + 1)
        let body = try XCTUnwrap(call.fixture.bob.server.requests(route).last?.httpBody)
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        XCTAssertFalse(batch.messages.isEmpty)
        XCTAssertTrue(batch.messages.allSatisfy { $0.type == CallEnvelope.type })
        if !foregroundDuringSend {
            XCTAssertEqual(call.rig.events.suffix(2), ["suspend", "end"])
            XCTAssertThrowsError(try call.fixture.bob.database.notifyExternalChanges())
        }
    }

    private func connect(_ call: SuspendedIncomingCall) async {
        let connected = expectation(description: "coordinator consumed the late candidate and connected")
        let events = await call.fixture.coordinator.events()
        let observer = Task {
            for await event in events where event == .phase(callId: call.callId, .connected) {
                connected.fulfill()
                return
            }
        }
        defer { observer.cancel() }
        call.fixture.peers.emit(.state(.connected))
        await fulfillment(of: [connected], timeout: 10)
    }

    private func ringingCall() async throws -> SuspendedIncomingCall {
        let rig = CallActionLifecycleRig()
        let fixture = try await VoIPPushFixture(lifecycle: rig.lifecycle)
        let (callId, envelope) = try await fixture.sealedOffer(age: 0)
        try fixture.serve([envelope])
        let reporter = RecordingCallSystem()
        let slot = CallKitBridgeSlot(
            launchState: { .registered(fixture.bob.credential) },
            isCurrent: { _ in true },
            make: { _, reporter in
                rig.events.append("resolve")
                return AppEnvironment.callKitBridge(
                    stack: fixture.stack, reporter: reporter, delivery: { fixture.delivery }, lifecycle: rig.lifecycle
                )
            }
        )
        slot.reporter = reporter
        let router = VoIPPushRouter(
            slot: slot, reporter: reporter, delivery: { fixture.delivery }, lifecycle: rig.lifecycle
        )
        var completed = false
        router.incomingPush(isVoIP: true) { completed = true }
        XCTAssertTrue(completed)
        await fulfillment(of: [rig.endings[0]], timeout: 30)
        let bridge = try XCTUnwrap(slot.current)
        await settle(bridge)
        let uuid = try XCTUnwrap(reporter.incomingUUIDs.first)
        let phase = await fixture.coordinator.activePhase
        XCTAssertEqual(phase, .incomingRinging)
        XCTAssertEqual(reporter.reports.last, .update(uuid, CallSystemUpdate(displayName: "Unknown", hasVideo: false)))
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        XCTAssertEqual(rig.events, ["begin:msgr.delivery.push", "resume", "resolve", "suspend", "end"])
        XCTAssertThrowsError(try fixture.bob.database.notifyExternalChanges(), "the pull must really suspend SQLite")
        return SuspendedIncomingCall(fixture: fixture, rig: rig, bridge: bridge, uuid: uuid, callId: callId)
    }

    private func perform(
        _ action: CallSystemAction,
        call: SuspendedIncomingCall,
        foregroundDuringSend: Bool = false
    ) async throws {
        let route = "PUT /v1/messages/\(call.fixture.aliceAci)"
        let submittedBefore = call.fixture.bob.server.requests(route).count
        let sending = expectation(description: "CallKit action committed its Signal update and reached the held relay")
        call.fixture.bob.server.hold(route) { sending.fulfill() }
        defer { call.fixture.bob.server.release(route) }
        XCTAssertTrue(call.bridge.perform(action))
        await fulfillment(of: [sending], timeout: 10)
        XCTAssertEqual(call.rig.events.suffix(4), [
            "begin:msgr.call.action", "resume", "begin:msgr.call.signaling", "resume",
        ])
        XCTAssertNoThrow(try call.fixture.bob.database.notifyExternalChanges())
        if foregroundDuringSend {
            let expiry = try XCTUnwrap(call.rig.expirations.last)
            call.rig.lifecycle.active()
            expiry()
        }
        call.fixture.bob.server.release(route)
        await settle(call.bridge)
        XCTAssertEqual(call.fixture.bob.server.requests(route).count, submittedBefore + 1)
        let body = try XCTUnwrap(call.fixture.bob.server.requests(route).last?.httpBody)
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: body)
        XCTAssertFalse(batch.messages.isEmpty)
        XCTAssertTrue(batch.messages.allSatisfy { $0.type == CallEnvelope.type })
        if !foregroundDuringSend {
            XCTAssertEqual(call.rig.events.suffix(2), ["suspend", "end"])
            XCTAssertThrowsError(try call.fixture.bob.database.notifyExternalChanges())
        }
    }

    private func settle(_ bridge: CallKitBridge) async {
        let done = expectation(description: "CallKit bridge reached terminal completion of its owned work")
        Task {
            await bridge.settle()
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 30)
    }
}

@MainActor
private struct SuspendedIncomingCall {
    let fixture: VoIPPushFixture
    let rig: CallActionLifecycleRig
    let bridge: CallKitBridge
    let uuid: UUID
    let callId: String
}

@MainActor
private final class CallActionLifecycleRig {
    var events: [String] = []
    var expirations: [@MainActor () -> Void] = []
    var endings: [XCTestExpectation] = []
    lazy var lifecycle = BackgroundDatabaseLifecycle(
        beginTask: { [unowned self] name, expiry in
            events.append("begin:\(name)")
            expirations.append(expiry)
            let ended = XCTestExpectation(description: "\(name) background task ended")
            endings.append(ended)
            return { [unowned self] in
                events.append("end")
                ended.fulfill()
            }
        },
        suspend: { [unowned self] in
            events.append("suspend")
            MsgrDatabase.suspend()
        },
        resume: { [unowned self] in
            events.append("resume")
            MsgrDatabase.resume()
        }
    )
}
