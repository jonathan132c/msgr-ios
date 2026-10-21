import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
import MsgrRegistration
import XCTest

/// How many bridges a slot built.
@MainActor
private final class BridgeMakes {
    var makes = 0
}

/// MSGR-8.5-IOS AC5: the PRODUCTION links between a PushKit delivery and the pull. `VoIPPushRouter` is every decision
/// of the PushKit delegate (`VoIPPushCoordinator` only forwards to it); the slot is `CallKitHub`'s
/// (`CallKitBridgeSlot`: reporter gate, launch-state gate, rebuild after teardown through the real `CallStack`
/// registry, async `start()`);
/// the bridge is `AppEnvironment.callKitBridge`'s composition; the pull is `AppEnvironment.voipPull` resolving the
/// process's `DeliveryHub`. Only the stack (fixture coordinator over Bob's store) and the launch state are the test's.
@MainActor
final class VoIPPushDelegateTests: XCTestCase {
    private static let pushRoute = "PUT /v1/accounts/push"

    /// The production slot / router wiring over `fixture`, with `DeliveryHub.current` = Bob's delivery model.
    @MainActor
    private final class Wiring {
        let slot: CallKitBridgeSlot
        let router: VoIPPushRouter
        let counter: BridgeMakes
        private let fixture: VoIPPushFixture

        init(
            _ fixture: VoIPPushFixture,
            reporter: RecordingCallSystem,
            installReporter: Bool = true,
            launchState: LaunchState? = nil
        ) {
            let counter = BridgeMakes()
            let key = "voip-delegate-\(UUID().uuidString)"
            let state = launchState ?? .registered(fixture.bob.credential)
            let slot = CallKitBridgeSlot(launchState: { state }, make: { _, reporter in
                counter.makes += 1
                let stack = CallStack.shared(key: key) { fixture.stack }
                return AppEnvironment.callKitBridge(stack: stack, reporter: reporter)
            })
            if installReporter {
                slot.reporter = reporter
            }
            self.fixture = fixture
            self.counter = counter
            self.slot = slot
            router = VoIPPushRouter(slot: slot, reporter: reporter)
            DeliveryHub.current = fixture.delivery
        }

        func tearDown() {
            if DeliveryHub.current === fixture.delivery {
                DeliveryHub.current = nil
            }
            CallStack.remove(coordinator: fixture.coordinator)
        }
    }

    func testAPushKitDeliveryIsReportedBeforeCompletionThenRingsThroughTheHubBridgeAndTheProductionPull() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let system = RecordingCallSystem()
        let wiring = Wiring(fixture, reporter: system)
        defer { wiring.tearDown() }
        let (callId, envelope) = try await fixture.sealedOffer(age: 2)
        try fixture.serve([envelope])

        var reportedAtCompletion: [RecordingCallSystem.Report]?
        wiring.router.incomingPush(isVoIP: true) { reportedAtCompletion = system.reports }

        let placeholder = try XCTUnwrap(system.incomingUUIDs.first, "the push was never reported")
        XCTAssertEqual(
            reportedAtCompletion,
            [.incoming(placeholder, CallKitFixture.placeholder)],
            "PushKit's completion ran before the push was reported"
        )
        let bridge = try XCTUnwrap(wiring.slot.current, "the delegate did not resolve the hub's bridge")
        await bridge.settle()

        XCTAssertEqual(system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .update(placeholder, CallSystemUpdate(displayName: "Unknown", hasVideo: false)),
        ])
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.callId, callId)
        XCTAssertEqual(fixture.bob.server.requests(VoIPPushFixture.getMessages).count, 1, "DeliveryHub was not pulled")
        XCTAssertEqual(fixture.bob.server.requests("DELETE /v1/messages/\(envelope.guid)").count, 1)
        XCTAssertEqual(wiring.counter.makes, 1)
    }

    func testWithoutAnInstalledReporterThePushIsStillReportedAndEndedAndNoBridgeIsBuilt() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let system = RecordingCallSystem()
        let wiring = Wiring(fixture, reporter: system, installReporter: false)
        defer { wiring.tearDown() }

        var completed = false
        wiring.router.incomingPush(isVoIP: true) { completed = true }

        XCTAssertTrue(completed)
        XCTAssertEqual(system.reports, [.unavailable])
        XCTAssertNil(wiring.slot.current)
        XCTAssertEqual(wiring.counter.makes, 0)
        XCTAssertTrue(fixture.bob.server.requests(VoIPPushFixture.getMessages).isEmpty)
    }

    /// A locked cold launch (`.unavailable`) or no registration: the push is reported and ended, nothing pulled.
    func testWithoutARegisteredLaunchStateThePushIsReportedUnavailableAndNothingIsPulled() async throws {
        for state in [LaunchState.unavailable, .needsRegistration] {
            let fixture = try await VoIPPushFixture()
            defer { fixture.bob.remove() }
            let system = RecordingCallSystem()
            let wiring = Wiring(fixture, reporter: system, launchState: state)
            defer { wiring.tearDown() }

            wiring.router.incomingPush(isVoIP: true) {}

            XCTAssertEqual(system.reports, [.unavailable], "\(state)")
            XCTAssertNil(wiring.slot.current, "\(state)")
            XCTAssertEqual(wiring.counter.makes, 0, "\(state)")
            XCTAssertTrue(fixture.bob.server.requests(VoIPPushFixture.getMessages).isEmpty, "\(state)")
        }
    }

    func testANonVoIPPushIsOnlyCompleted() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let system = RecordingCallSystem()
        let wiring = Wiring(fixture, reporter: system)
        defer { wiring.tearDown() }

        var completed = false
        wiring.router.incomingPush(isVoIP: false) { completed = true }

        XCTAssertTrue(completed)
        XCTAssertTrue(system.reports.isEmpty)
        XCTAssertEqual(wiring.counter.makes, 0)
    }

    /// The slot keeps its bridge while the coordinator is current, subscribes it (async `start()`: a socket-path offer
    /// with no push rings only through that subscription), and rebuilds it after an account teardown.
    func testTheHubBridgeIsKeptSubscribedAndRebuiltAfterTheCoordinatorIsRetired() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let system = RecordingCallSystem()
        let wiring = Wiring(fixture, reporter: system)
        defer { wiring.tearDown() }

        let first = try XCTUnwrap(wiring.slot.resolve())
        XCTAssertTrue(wiring.slot.resolve() === first)
        XCTAssertEqual(wiring.counter.makes, 1)
        await wiring.slot.starting?.value

        let (callId, envelope) = try await fixture.sealedOffer(age: 2)
        try fixture.serve([envelope])
        _ = try await fixture.delivery.handlePush()
        try await waitForCallKit("the hub bridge reporting the socket-path offer") { !system.incomingUUIDs.isEmpty }
        let uuid = try XCTUnwrap(system.incomingUUIDs.first)
        XCTAssertEqual(system.reports, [.incoming(uuid, CallSystemUpdate(displayName: "Unknown", hasVideo: false))])
        let session = await fixture.coordinator.activeSession
        XCTAssertEqual(session?.callId, callId)

        CallStack.remove(coordinator: fixture.coordinator)
        let rebuilt = try XCTUnwrap(wiring.slot.resolve())
        XCTAssertFalse(rebuilt === first, "a retired coordinator's bridge was reused")
        XCTAssertEqual(wiring.counter.makes, 2)
        XCTAssertTrue(wiring.slot.resolve() === rebuilt)
    }

    /// The production pull with no `DeliveryModel` (no readable credential): the placeholder ends as failed.
    func testTheProductionPullWithoutADeliveryModelEndsThePlaceholderAsFailed() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let system = RecordingCallSystem()
        let bridge = AppEnvironment.callKitBridge(stack: fixture.stack, reporter: system, delivery: { nil })
        await bridge.start()

        let placeholder = bridge.receiveVoIPPush()
        await bridge.settle()

        XCTAssertEqual(system.reports, [
            .incoming(placeholder, CallKitFixture.placeholder),
            .ended(placeholder, .failed),
        ])
        XCTAssertTrue(fixture.bob.server.requests(VoIPPushFixture.getMessages).isEmpty)
    }

    /// The delegate's `didUpdate`: a VoIP token reaches `DeliveryHub`'s model as `apns-voip`; another type is ignored.
    func testTheDelegateTokenReachesTheHubsDeliveryModelAsApnsVoIP() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let wiring = Wiring(fixture, reporter: RecordingCallSystem())
        defer { wiring.tearDown() }
        fixture.bob.server.on(Self.pushRoute, RouteResponse(status: 204, body: Data()))

        wiring.router.tokenUpdated(Data([0x0A]), isVoIP: false)
        XCTAssertNil(fixture.delivery.pendingVoIPUpload)

        wiring.router.tokenUpdated(Data([0xC0, 0xFF, 0xEE]), isVoIP: true)
        let confirmed = await fixture.delivery.pendingVoIPUpload?.value
        XCTAssertEqual(confirmed, true)
        let bodies = fixture.bob.server.requests(Self.pushRoute).compactMap { request in
            request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        }
        XCTAssertEqual(bodies, [#"{"platform":"apns-voip","token":"c0ffee"}"#])
    }
}
