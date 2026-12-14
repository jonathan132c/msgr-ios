import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrRegistration
import XCTest

/// MSGR-32.14-IOS AC3 (the phone consents during linking, in the production flow): with a hand-off sink the PRODUCTION
/// `DeviceLinkModel` keeps the provisioning socket open and delivers the link session's one-shot key — only after the
/// link succeeded and before the shell's install — so the phone's later decision can be opened; on any failure the
/// socket is cancelled and nothing is handed over; without a sink it behaves exactly as before.
@MainActor
final class DeviceLinkModelHistoryTests: XCTestCase {
    private final class Exchange: DeviceLinkExchanging, @unchecked Sendable {
        let failure: DeviceLinkExchangeFailure?

        init(failure: DeviceLinkExchangeFailure? = nil) {
            self.failure = failure
        }

        func link(_: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
            if let failure {
                throw failure
            }
            return DeviceCredential(aci: DeviceLinkTestSupport.aci, deviceId: 2, password: "p")
        }
    }

    private final class Log {
        var events: [String] = []
        var handoffs: [HistoryHandoff] = []
    }

    private static let never: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(3600))
    }

    private func linkedModel(
        _ connector: FakeProvisioningConnector,
        exchange: Exchange,
        log: Log,
        withSink: Bool
    ) -> DeviceLinkModel {
        var sink: (@MainActor (HistoryHandoff) -> Void)?
        if withSink {
            sink = { handoff in
                log.events.append("handoff")
                log.handoffs.append(handoff)
            }
        }
        return DeviceLinkModel(
            connector: connector, provisioner: NewDeviceProvisioner(), exchange: exchange, sleep: Self.never,
            historyHandoff: sink
        ) { _ in log.events.append("linked") }
    }

    private func deliverEnvelope(
        _ model: DeviceLinkModel,
        _ connector: FakeProvisioningConnector
    ) async throws -> Data {
        model.start()
        await awaitLinkState("the QR shows") { DeviceLinkTestSupport.code(model) != nil }
        let code = try XCTUnwrap(DeviceLinkTestSupport.code(model))
        try XCTUnwrap(connector.channels.first)
            .complete(.success(DeviceLinkTestSupport.sealed(for: code.publicKey, identity: IdentityKeyPair.generate())))
        return code.publicKey
    }

    func testASuccessfulLinkHandsOverTheOpenSocketAndTheKeyBeforeTheShellInstalls() async throws {
        let connector = FakeProvisioningConnector()
        let log = Log()
        let model = linkedModel(connector, exchange: Exchange(), log: log, withSink: true)

        let publicKey = try await deliverEnvelope(model, connector)
        await awaitLinkState("linked") {
            if case .readyForInitialSync = model.state {
                return true
            }
            return false
        }

        XCTAssertEqual(log.events, ["handoff", "linked"], "the hand-off precedes the registration install")
        let handoff = try XCTUnwrap(log.handoffs.first)
        XCTAssertEqual(
            handoff.binding,
            HistoryTransferEnvelope.Binding(
                aci: DeviceLinkTestSupport.aci, deviceId: 2, linkCode: DeviceLinkTestSupport.linkCode
            )
        )
        XCTAssertEqual(connector.channels.first?.cancelCount, 0, "the socket stays open for the decision")
        XCTAssertGreaterThan(handoff.linkStartedAt, 0)
        // The retained key opens the phone's decision sealed to the very key the QR showed, once.
        let decision = HistoryTransferEnvelope.Plaintext(startFreshFor: handoff.binding)
        let body = try HistoryTransferEnvelope.seal(decision.encoded(), to: publicKey)
        XCTAssertEqual(handoff.key.open(body, expecting: handoff.binding), decision)
        XCTAssertTrue(handoff.key.isDiscarded)
        XCTAssertEqual(String(describing: handoff), "HistoryHandoff(<redacted>)")
    }

    func testAFailedExchangeCancelsTheSocketAndHandsNothingOver() async throws {
        let connector = FakeProvisioningConnector()
        let log = Log()
        let model = linkedModel(connector, exchange: Exchange(failure: .network), log: log, withSink: true)

        _ = try await deliverEnvelope(model, connector)
        await awaitLinkState("failed") { model.state == .failed(.network) }

        XCTAssertTrue(log.handoffs.isEmpty)
        XCTAssertEqual(log.events, [], "neither the hand-off nor the install ran")
        XCTAssertEqual(connector.channels.first?.cancelCount, 1, "the socket got the explicit stop")
    }

    func testWithoutASinkTheSocketClosesAsSoonAsTheEnvelopeIsReceived() async throws {
        let connector = FakeProvisioningConnector()
        let log = Log()
        let model = linkedModel(connector, exchange: Exchange(), log: log, withSink: false)

        _ = try await deliverEnvelope(model, connector)
        await awaitLinkState("linked") {
            if case .readyForInitialSync = model.state {
                return true
            }
            return false
        }

        XCTAssertEqual(log.events, ["linked"])
        XCTAssertEqual(connector.channels.first?.cancelCount, 1, "today's cancel-after-receive behaviour")
    }

    func testARefusedEnvelopeRetainsNoKey() async throws {
        let connector = FakeProvisioningConnector()
        let log = Log()
        let model = linkedModel(connector, exchange: Exchange(), log: log, withSink: true)
        model.start()
        await awaitLinkState("the QR shows") { DeviceLinkTestSupport.code(model) != nil }
        let stranger = PrivateKey.generate().publicKey.serialize()

        try XCTUnwrap(connector.channels.first)
            .complete(.success(DeviceLinkTestSupport.sealed(for: stranger, identity: IdentityKeyPair.generate())))
        await awaitLinkState("refused") { model.state == .failed(.refused) }

        XCTAssertTrue(log.handoffs.isEmpty)
        XCTAssertEqual(connector.channels.first?.cancelCount, 1)
    }
}
