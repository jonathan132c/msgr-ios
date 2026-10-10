import Foundation
import MsgrAPI
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

/// Resend honours the server's `nextCodeAt` and a 429 `retryAfter`, measured on an injected clock.
@MainActor
final class ResendCountdownTests: XCTestCase {
    func testResendIsRefusedBeforeNextCodeAtAndAllowedAfter() async {
        let clock = TestClock()
        let server = Fixture.server(clock: clock, nextCodeInSeconds: 60)
        let machine = Fixture.machine(server, keychain: InMemoryKeychain(), clock: clock)
        await machine.enterNumber(Fixture.number)
        XCTAssertEqual(machine.state, .awaitingCode(resendAvailableAt: clock.now.addingTimeInterval(60)))

        clock.advance(59)
        let early = await machine.resendCode()
        XCTAssertFalse(early)
        XCTAssertEqual(server.requests(Fixture.requestCode).count, 1, "a refused resend sends nothing")

        clock.advance(1)
        let onTime = await machine.resendCode()
        XCTAssertTrue(onTime)
        XCTAssertEqual(server.requests(Fixture.requestCode).count, 2)
        XCTAssertFalse(machine.isResending)
    }

    func testRateLimitedResendExtendsTheWindowByRetryAfter() async {
        let clock = TestClock()
        let server = RouteStubURLProtocol.makeServer()
        server.on(Fixture.createSession, .json(200, #"{"sessionId":"S1","nextCodeAt":0}"#))
        server.on(Fixture.requestCode, .json(200, "{}"), .json(429, #"{"retryAfter":30}"#))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain(), clock: clock)
        await machine.enterNumber(Fixture.number)

        await machine.resendCode()

        XCTAssertEqual(machine.state, .awaitingCode(resendAvailableAt: clock.now.addingTimeInterval(30)))
        XCTAssertEqual(machine.failure, .rateLimited(retryAfter: 30))
        let refused = await machine.resendCode()
        XCTAssertFalse(refused)
        XCTAssertEqual(server.requests(Fixture.requestCode).count, 2)
    }

    func testRetryAfterHeaderIsHonouredWhenTheBodyNamesNone() async {
        let clock = TestClock()
        let server = RouteStubURLProtocol.makeServer()
        server.on(Fixture.createSession, .json(200, #"{"sessionId":"S1","nextCodeAt":0}"#))
        server.on(Fixture.requestCode, RouteResponse(status: 429, headers: ["Retry-After": "45"]))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain(), clock: clock)

        await machine.enterNumber(Fixture.number)

        XCTAssertEqual(machine.state, .awaitingCode(resendAvailableAt: clock.now.addingTimeInterval(45)))
        XCTAssertEqual(machine.failure, .rateLimited(retryAfter: 45))
    }

    func testNoCountdownWhenNextCodeAtHasPassed() async {
        let clock = TestClock()
        let server = Fixture.server(clock: clock, nextCodeInSeconds: -5)
        let machine = Fixture.machine(server, keychain: InMemoryKeychain(), clock: clock)

        await machine.enterNumber(Fixture.number)

        XCTAssertEqual(machine.state, .awaitingCode(resendAvailableAt: nil))
        let resent = await machine.resendCode()
        XCTAssertTrue(resent)
    }

    func testFirstCodeRequestFailingForANonRateReasonReturnsToTheNumber() async {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Fixture.createSession, .json(200, #"{"sessionId":"S1","nextCodeAt":0}"#))
        server.on(Fixture.requestCode, .json(500, "{}"))
        let machine = Fixture.machine(server, keychain: InMemoryKeychain())

        await machine.enterNumber(Fixture.number)

        XCTAssertEqual(machine.state, .enteringNumber)
        XCTAssertEqual(machine.failure, .server(status: 500))
    }
}
