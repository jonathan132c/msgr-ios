import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrRegistration
import MsgrSecurity
import XCTest

/// The routes and helpers the registration suites share.
enum Fixture {
    static let sessionId = "S1"
    static let aci = "9d0652a3-dcc3-4d11-975f-74d61598733f"
    static let createSession = "POST /v1/registration/session"
    static let requestCode = "POST /v1/registration/session/\(sessionId)/code"
    static let verify = "PUT /v1/registration/session/\(sessionId)/verify"
    static let register = "POST /v1/registration"

    static var number: E164 {
        guard let number = E164("+15550101234") else { preconditionFailure("fixture number is valid") }
        return number
    }

    static var code: VerificationCode {
        guard let code = VerificationCode("123456") else { preconditionFailure("fixture code is valid") }
        return code
    }

    static var deviceName: DeviceName {
        guard let name = DeviceName("Test iPhone") else { preconditionFailure("fixture name is valid") }
        return name
    }

    static let registered = RouteResponse.json(200, #"{"aci":"\#(aci)","deviceId":1}"#)

    /// A server answering the session, code and verify routes; `POST /registration` is left to the test.
    static func server(clock: TestClock, nextCodeInSeconds: TimeInterval = 0) -> RouteStubURLProtocol.Server {
        let server = RouteStubURLProtocol.makeServer()
        server.on(
            createSession,
            .json(200, #"{"sessionId":"\#(sessionId)","nextCodeAt":\#(clock.epochMillis(after: nextCodeInSeconds))}"#)
        )
        server.on(requestCode, .json(200, "{}"))
        server.on(verify, .json(200, #"{"verified":true}"#))
        return server
    }

    @MainActor
    static func machine(
        _ server: RouteStubURLProtocol.Server,
        keychain: any KeychainStoring,
        clock: TestClock = TestClock()
    ) -> RegistrationMachine {
        RegistrationMachine(
            client: server.client,
            credentialStore: CredentialStore(keychain: keychain),
            deviceName: deviceName,
            now: { clock.now }
        )
    }

    /// Runs enterNumber → enterCode, leaving the machine `.verified`.
    @MainActor
    static func verify(_ machine: RegistrationMachine) async {
        await machine.enterNumber(number)
        await machine.enterCode(code)
    }

    /// The JSON object a captured request carried.
    static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody, "request carried no body")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], "body is not a JSON object")
    }
}
