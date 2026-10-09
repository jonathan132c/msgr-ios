import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

/// AC2: a 423 moves to `.needsRegistrationLockPin`; the PIN resubmit carries `registrationLock.pin` and reuses the
/// first attempt's key material.
@MainActor
final class RegistrationLockTests: XCTestCase {
    func testLockedNumberAsksForThePinAndResubmitsWithIt() async throws {
        let server = Fixture.server(clock: TestClock())
        server.on(Fixture.register, .json(423, #"{"timeRemaining":600000}"#), Fixture.registered)
        let keychain = InMemoryKeychain()
        let machine = Fixture.machine(server, keychain: keychain)
        await Fixture.verify(machine)

        await machine.register()

        XCTAssertEqual(machine.state, .needsRegistrationLockPin(timeRemaining: 600_000))
        XCTAssertNil(machine.failure, "a first 423 is a prompt, not an error")
        XCTAssertEqual(keychain.accounts, [], "nothing is stored before the server accepts the registration")
        let first = try Fixture.body(XCTUnwrap(server.requests(Fixture.register).first))
        XCTAssertNil(first["registrationLock"])

        await machine.register(pin: RegistrationLockPin("123456"))

        let attempts = server.requests(Fixture.register)
        XCTAssertEqual(attempts.count, 2)
        let second = try Fixture.body(attempts[1])
        let lock = try XCTUnwrap(second["registrationLock"] as? [String: Any])
        XCTAssertEqual(lock["pin"] as? String, "123456")
        XCTAssertEqual(second["identityKey"] as? String, first["identityKey"] as? String)
        XCTAssertEqual(second["registrationId"] as? Int, first["registrationId"] as? Int)
        XCTAssertEqual(second["sessionId"] as? String, first["sessionId"] as? String)
        let firstDevice = try XCTUnwrap(first["device"] as? [String: Any])
        let secondDevice = try XCTUnwrap(second["device"] as? [String: Any])
        XCTAssertEqual(secondDevice["password"] as? String, firstDevice["password"] as? String)

        guard case .registered = machine.state else {
            return XCTFail("expected .registered, got \(machine.state)")
        }
        XCTAssertEqual(keychain.accounts, ["deviceCredential", "identityKeyPair", "registrationId"])
        XCTAssertNil(try keychain.get(account: "pin"))
        XCTAssertFalse(try XCTUnwrap(keychain.get(.deviceCredential)).contains(Data("123456".utf8)))
    }

    func testWrongPinStaysOnThePinScreen() async {
        let server = Fixture.server(clock: TestClock())
        server.on(
            Fixture.register,
            .json(423, #"{"timeRemaining":600000}"#),
            .json(423, #"{"timeRemaining":540000}"#)
        )
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())
        await Fixture.verify(machine)
        await machine.register()

        await machine.register(pin: RegistrationLockPin("000000"))

        XCTAssertEqual(machine.state, .needsRegistrationLockPin(timeRemaining: 540_000))
        XCTAssertEqual(machine.failure, .incorrectPin)
    }

    func testPinScreenRefusesASubmitWithoutAPin() async {
        let server = Fixture.server(clock: TestClock())
        server.on(Fixture.register, .json(423, #"{"timeRemaining":600000}"#))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())
        await Fixture.verify(machine)
        await machine.register()

        await machine.register()

        XCTAssertEqual(server.requests(Fixture.register).count, 1)
        XCTAssertEqual(machine.state, .needsRegistrationLockPin(timeRemaining: 600_000))
    }
}
