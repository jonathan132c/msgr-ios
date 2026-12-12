import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import MsgrRegistration
import XCTest

/// MSGR-32.2-IOS AC4 (Show a new code) and the link screen's distinct endings: the explicit stop is no failure, the
/// timer expiry (server 4408 or the local 10 minutes) is `.expired`, a transport failure is `.network` and a refused
/// envelope is `.refused` — never confused with one another.
@MainActor
final class DeviceLinkModelTests: XCTestCase {
    private final class RecordingExchange: DeviceLinkExchanging, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0

        var callCount: Int {
            lock.withLock { calls }
        }

        func link(_: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
            lock.withLock { calls += 1 }
            return DeviceCredential(aci: DeviceLinkTestSupport.aci, deviceId: 3, password: "p")
        }
    }

    /// An exchange whose `PUT /devices/link` leg ends in `failure`.
    private final class ThrowingExchange: DeviceLinkExchanging, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private let failure: DeviceLinkExchangeFailure

        init(_ failure: DeviceLinkExchangeFailure) {
            self.failure = failure
        }

        var callCount: Int {
            lock.withLock { calls }
        }

        func link(_: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
            lock.withLock { calls += 1 }
            throw failure
        }
    }

    private final class SleepLog: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [Duration] = []

        var durations: [Duration] {
            lock.withLock { asked }
        }

        func record(_ duration: Duration) {
            lock.withLock { asked.append(duration) }
        }
    }

    /// A timer that never fires within a test (cancellable, so the model's cleanup ends it).
    private static let never: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(3600))
    }

    private func model(
        _ connector: FakeProvisioningConnector,
        provisioner: NewDeviceProvisioner = NewDeviceProvisioner(),
        exchange: RecordingExchange = RecordingExchange(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = DeviceLinkModelTests.never
    ) -> DeviceLinkModel {
        DeviceLinkModel(connector: connector, provisioner: provisioner, exchange: exchange, sleep: sleep) { _ in }
    }

    private func showing(_ model: DeviceLinkModel, address: String) async -> LinkingQRPayload? {
        await awaitLinkState("the QR for \(address) shows") { DeviceLinkTestSupport.code(model)?.address == address }
        return DeviceLinkTestSupport.code(model)
    }

    func testShowNewCodeShowsANewKeyAndAddressAndRefusesTheOldOne() async throws {
        let connector = FakeProvisioningConnector()
        let provisioner = NewDeviceProvisioner()
        let model = model(connector, provisioner: provisioner)
        model.start()
        let shownFirst = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")
        let first = try XCTUnwrap(shownFirst)

        model.showNewCode()
        let shownSecond = await showing(model, address: "BBBBBBBBBBBBBBBBBBBBBB")
        let second = try XCTUnwrap(shownSecond)

        XCTAssertNotEqual(second.publicKey, first.publicKey, "a new key pair")
        XCTAssertNotEqual(second.address, first.address, "a new address")
        XCTAssertEqual(connector.channels.first?.cancelCount, 1, "the old socket got the explicit stop")
        XCTAssertEqual(connector.channels.count, 2)
        if case .failed = model.state {
            XCTFail("the explicit stop is not a failure")
        }
        let forOld = try DeviceLinkTestSupport.sealed(for: first.publicKey, identity: IdentityKeyPair.generate())
        XCTAssertThrowsError(try provisioner.receive(forOld, at: first.address)) { error in
            XCTAssertEqual(error as? NewDeviceRefusal, .unknownAddress)
        }
    }

    func testTheServersTimeoutCloseIsExpired() async throws {
        let connector = FakeProvisioningConnector()
        let model = model(connector)
        model.start()
        _ = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")

        try XCTUnwrap(connector.channels.first).complete(.failure(.expired))

        await awaitLinkState("expired") { model.state == .failed(.expired) }
    }

    func testTheLocalTenMinuteTimerExpiresTheCodeAndClosesTheSocket() async {
        let log = SleepLog()
        let connector = FakeProvisioningConnector()
        let model = model(connector, sleep: { duration in log.record(duration) })
        model.start()

        await awaitLinkState("the local timer expired the code") { model.state == .failed(.expired) }

        XCTAssertEqual(log.durations, [.seconds(600)])
        XCTAssertEqual(connector.channels.first?.cancelCount, 1)
    }

    func testATransportFailureIsNetworkNotRefused() async throws {
        let unreachable = FakeProvisioningConnector()
        unreachable.failure = .network
        let first = model(unreachable)
        first.start()
        await awaitLinkState("network") { first.state == .failed(.network) }

        let dropped = FakeProvisioningConnector()
        let second = model(dropped)
        second.start()
        _ = await showing(second, address: "AAAAAAAAAAAAAAAAAAAAAA")
        try XCTUnwrap(dropped.channels.first).complete(.failure(.closed))
        await awaitLinkState("network") { second.state == .failed(.network) }
    }

    func testARefusedEnvelopeIsRefusedAndNeverSpent() async throws {
        let connector = FakeProvisioningConnector()
        let exchange = RecordingExchange()
        let model = model(connector, exchange: exchange)
        model.start()
        _ = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")
        let stranger = PrivateKey.generate().publicKey.serialize()

        try XCTUnwrap(connector.channels.first)
            .complete(.success(DeviceLinkTestSupport.sealed(for: stranger, identity: IdentityKeyPair.generate())))

        await awaitLinkState("refused") { model.state == .failed(.refused) }
        XCTAssertEqual(exchange.callCount, 0, "a refused envelope never reaches PUT /devices/link")
    }

    func testAValidEnvelopeReachesReadyForInitialSync() async throws {
        let connector = FakeProvisioningConnector()
        let exchange = RecordingExchange()
        let linked = LinkedLog()
        let model = DeviceLinkModel(
            connector: connector, provisioner: NewDeviceProvisioner(), exchange: exchange, sleep: Self.never
        ) { linked.credentials.append($0) }
        model.start()
        let shown = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")
        let code = try XCTUnwrap(shown)

        try XCTUnwrap(connector.channels.first)
            .complete(.success(DeviceLinkTestSupport.sealed(for: code.publicKey, identity: IdentityKeyPair.generate())))

        await awaitLinkState("linked") {
            if case .readyForInitialSync = model.state {
                return true
            }
            return false
        }
        XCTAssertEqual(linked.credentials.map(\.deviceId), [3], "the shell's install ran exactly once")
        XCTAssertFalse(model.canShowNewCode)
    }

    /// MSGR-11.239-IOS: a rollback that failed is NOT the clean refusal ("That code didn't work"): the iPad may still
    /// hold the phone's profile key, so it ends in its own state with its own line. Written against existing API only,
    /// so it is red on the pre-fix mapping (`.couldNotRollBack` -> `.refused`).
    func testAFailedRollbackIsNotShownAsACleanRefusal() async throws {
        let exchange = ThrowingExchange(.couldNotRollBack)
        let connector = FakeProvisioningConnector()
        let model = DeviceLinkModel(
            connector: connector, provisioner: NewDeviceProvisioner(), exchange: exchange, sleep: Self.never
        ) { _ in }
        model.start()
        let shown = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")
        let code = try XCTUnwrap(shown)

        try XCTUnwrap(connector.channels.first)
            .complete(.success(DeviceLinkTestSupport.sealed(for: code.publicKey, identity: IdentityKeyPair.generate())))

        await awaitLinkState("a failure") {
            if case .failed = model.state {
                return true
            }
            return false
        }
        XCTAssertNotEqual(model.state, .failed(.refused))
        XCTAssertNotEqual(DeviceLinkPresenter.failureLine(model.state), DeviceLinkPresenter.failure(.refused))
    }

    func testAFailedRollbackFailsAsIncomplete() async throws {
        let exchange = ThrowingExchange(.couldNotRollBack)
        let connector = FakeProvisioningConnector()
        let model = DeviceLinkModel(
            connector: connector, provisioner: NewDeviceProvisioner(), exchange: exchange, sleep: Self.never
        ) { _ in }
        model.start()
        let shown = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")
        let code = try XCTUnwrap(shown)

        try XCTUnwrap(connector.channels.first)
            .complete(.success(DeviceLinkTestSupport.sealed(for: code.publicKey, identity: IdentityKeyPair.generate())))

        await awaitLinkState("incomplete") { model.state == .failed(.incomplete) }
        XCTAssertEqual(exchange.callCount, 1, "the code was spent once")
        XCTAssertTrue(model.canShowNewCode, "a retry is offered")
    }

    func testAfterAFailureShowNewCodeStartsAgain() async throws {
        let connector = FakeProvisioningConnector()
        let model = model(connector)
        model.start()
        _ = await showing(model, address: "AAAAAAAAAAAAAAAAAAAAAA")
        try XCTUnwrap(connector.channels.first).complete(.failure(.expired))
        await awaitLinkState("expired") { model.state == .failed(.expired) }

        model.showNewCode()

        _ = await showing(model, address: "BBBBBBBBBBBBBBBBBBBBBB")
    }

    func testThePresenterKeepsEveryFailureApartAndTheDeviceLimitCopy() {
        XCTAssertEqual(DeviceLinkPresenter.failure(.deviceLimit), "This account already has 5 linked devices")
        let reasons: [DeviceLinkFailureReason] = [.deviceLimit, .expired, .network, .refused, .incomplete]
        let lines = reasons.map(DeviceLinkPresenter.failure)
        XCTAssertEqual(Set(lines).count, 5)
        XCTAssertEqual(DeviceLinkPresenter.title, "Link this iPad to your phone")
        XCTAssertEqual(DeviceLinkPresenter.status(.showing(qrText: "x")), "Waiting for your phone")
        XCTAssertEqual(DeviceLinkPresenter.newCode, "Show a new code")
        XCTAssertEqual(DeviceLinkPresenter.steps.count, 3)
    }

    /// VoiceOver is told when linking fails: the failure line is the announced value, nil in every other state, and
    /// the same failure after a new code (which passes through a non-failure state) is announced again.
    func testAFailureIsAnnouncedOnceWhenItAppears() {
        XCTAssertNil(DeviceLinkPresenter.failureLine(.showing(qrText: "x")))
        XCTAssertNil(DeviceLinkPresenter.failureLine(.connecting))
        let expired = DeviceLinkPresenter.failureLine(.failed(.expired))
        XCTAssertEqual(expired, DeviceLinkPresenter.failure(.expired))
        XCTAssertEqual(RegistrationAnnouncement.failure(previous: nil, current: expired), expired)
        XCTAssertNil(RegistrationAnnouncement.failure(previous: expired, current: expired))
        XCTAssertNil(RegistrationAnnouncement.failure(previous: expired, current: nil))
    }
}
