import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

/// AC1: the happy path's request bodies and what lands in the Keychain.
@MainActor
final class RegistrationMachineTests: XCTestCase {
    func testHappyPathSendsWellFormedRegistrationAndStoresAllThreeItems() async throws {
        let server = Fixture.server(clock: TestClock())
        server.on(Fixture.register, Fixture.registered)
        let keychain = InMemoryKeychain()
        let machine = Fixture.machine(server, keychain: keychain)

        await machine.enterNumber(Fixture.number)
        XCTAssertEqual(machine.state, .awaitingCode(resendAvailableAt: nil))
        await machine.enterCode(Fixture.code)
        XCTAssertEqual(machine.state, .verified)
        await machine.register()

        XCTAssertNil(machine.failure)
        XCTAssertEqual(
            server.requests.map(RouteStubURLProtocol.route(of:)),
            [Fixture.createSession, Fixture.requestCode, Fixture.verify, Fixture.register]
        )
        XCTAssertEqual(try Fixture.body(server.requests[0])["number"] as? String, "+15550101234")
        XCTAssertEqual(try Fixture.body(server.requests[1])["transport"] as? String, "sms")
        XCTAssertEqual(try Fixture.body(server.requests[2])["code"] as? String, "123456")

        let body = try Fixture.body(XCTUnwrap(server.requests(Fixture.register).first))
        XCTAssertEqual(body["sessionId"] as? String, Fixture.sessionId)
        let identityKey = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(body["identityKey"] as? String)))
        XCTAssertEqual(identityKey.count, 33)
        XCTAssertEqual(identityKey.first, 0x05)
        let registrationId = try XCTUnwrap(body["registrationId"] as? Int)
        XCTAssertTrue((1 ... 16380).contains(registrationId), "\(registrationId)")
        let device = try XCTUnwrap(body["device"] as? [String: Any])
        let password = try XCTUnwrap(device["password"] as? String)
        XCTAssertEqual(password.count, 44)
        XCTAssertEqual(Data(base64Encoded: password)?.count, 32)
        XCTAssertNil(body["registrationLock"], "no PIN on a first attempt")

        let credentialJSON = try XCTUnwrap(keychain.get(.deviceCredential))
        let credential = try XCTUnwrap(JSONSerialization.jsonObject(with: credentialJSON) as? [String: Any])
        XCTAssertEqual(credential["aci"] as? String, Fixture.aci)
        XCTAssertEqual(credential["deviceId"] as? Int, 1)
        XCTAssertEqual(credential["password"] as? String, password)
        let pair = try IdentityKeyPair(bytes: XCTUnwrap(keychain.get(.identityKeyPair)))
        XCTAssertEqual(pair.publicKey.serialize(), identityKey)
        XCTAssertEqual(try keychain.get(.registrationId), Data(String(registrationId).utf8))

        let name = try XCTUnwrap(device["name"] as? String)
        XCTAssertNotEqual(name, Fixture.deviceName.value)
        XCTAssertEqual(try DeviceNameCipher.decrypt(name, identityKeyPair: pair), Fixture.deviceName.value)

        let stored = DeviceCredential(aci: Fixture.aci, deviceId: 1, password: password)
        XCTAssertEqual(machine.state, .registered(stored))
        XCTAssertEqual(CredentialStore(keychain: keychain).launchState(), .registered(stored))
    }

    func testIncorrectCodeStaysOnTheCodeScreen() async {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Fixture.createSession, .json(200, #"{"sessionId":"S1","nextCodeAt":0}"#))
        server.on(Fixture.requestCode, .json(200, "{}"))
        server.on(Fixture.verify, .json(200, #"{"verified":false}"#))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())

        await Fixture.verify(machine)

        XCTAssertEqual(machine.state, .awaitingCode(resendAvailableAt: nil))
        XCTAssertEqual(machine.failure, .incorrectCode)
    }

    func testExpiredSessionOnVerifyRestartsFromTheNumber() async {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Fixture.createSession, .json(200, #"{"sessionId":"S1","nextCodeAt":0}"#))
        server.on(Fixture.requestCode, .json(200, "{}"))
        server.on(Fixture.verify, .json(410, "{}"))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())

        await Fixture.verify(machine)

        XCTAssertEqual(machine.state, .enteringNumber)
        XCTAssertEqual(machine.failure, .sessionExpired)
    }

    func testNetworkFailureOnRegisterKeepsTheVerifiedSessionForARetry() async {
        let server = Fixture.server(clock: TestClock())
        let keychain = InMemoryKeychain()
        let machine = Fixture.machine(server, keychain: keychain)
        await Fixture.verify(machine)

        await machine.register()

        XCTAssertEqual(machine.failure, .network, "no POST /registration scripted: the stub fails the request")
        XCTAssertEqual(machine.state, .verified)
        XCTAssertEqual(keychain.accounts, [])
    }

    func testCallsOutOfOrderAreIgnored() async {
        let server = Fixture.server(clock: TestClock())
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())

        await machine.enterCode(Fixture.code)
        await machine.register()
        await machine.register(pin: RegistrationLockPin("123456"))

        XCTAssertEqual(machine.state, .enteringNumber)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testStartOverDuringAnInFlightVerifyDropsTheLateResult() async {
        let server = Fixture.server(clock: TestClock())
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())
        await machine.enterNumber(Fixture.number)
        let arrived = expectation(description: "verify request reached the server")
        server.hold(Fixture.verify) { arrived.fulfill() }

        let verifying = Task { await machine.enterCode(Fixture.code) }
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertEqual(machine.state, .verifying)
        machine.startOver()
        server.release(Fixture.verify)
        await verifying.value

        XCTAssertEqual(machine.state, .enteringNumber, "a verify answered after start-over must not move the machine")
        XCTAssertNil(machine.failure)
        await machine.register()
        XCTAssertTrue(server.requests(Fixture.register).isEmpty)
    }

    func testFailureMappingNeverCarriesAResponseBody() {
        let echo = Data(#"{"number":"+15550101234"}"#.utf8)
        XCTAssertEqual(RegistrationMachine.failure(for: .http(status: 400, body: echo)), .server(status: 400))
        XCTAssertEqual(RegistrationMachine.failure(for: .http(status: 410, body: echo)), .sessionExpired)
        XCTAssertEqual(RegistrationMachine.failure(for: .http(status: 404, body: echo)), .sessionExpired)
        XCTAssertEqual(RegistrationMachine.failure(for: .transport(URLError(.notConnectedToInternet))), .network)
        XCTAssertEqual(RegistrationMachine.failure(for: .rateLimited(retryAfter: 7)), .rateLimited(retryAfter: 7))
        XCTAssertEqual(RegistrationMachine.failure(for: .undecodableResponse(status: 200)), .server(status: 200))
    }

    func testStateAndFailureDescriptionsNeverContainTheNumberOrCode() async {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Fixture.createSession, .json(200, #"{"sessionId":"S1","nextCodeAt":0}"#))
        server.on(Fixture.requestCode, .json(200, "{}"))
        server.on(Fixture.verify, .json(400, #"{"number":"+15550101234","code":"123456"}"#))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())

        await Fixture.verify(machine)

        let rendered = [
            "\(machine.state)",
            String(reflecting: machine.state),
            "\(String(describing: machine.failure))",
            String(reflecting: machine.failure),
        ]
        for text in rendered {
            XCTAssertFalse(text.contains("5550101234"), text)
            XCTAssertFalse(text.contains("123456"), text)
        }
        XCTAssertEqual(machine.failure, .server(status: 400))
    }
}
