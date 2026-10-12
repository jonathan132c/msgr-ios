import Foundation
@testable import MsgrAPI
import MsgrCore
import XCTest

/// MSGR-4.8-IOS: the registration-lock routes (MSGR-1.4-SERVER). Setting the PIN is `PUT
/// /v1/accounts/registration-lock` with exactly `{"pin":"123456"}` under device auth; clearing it is a body-less
/// `DELETE` on the same path.
final class MsgrClientRegistrationLockTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    func testSettingThePinPutsExactlyThePinBody() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let pin = try XCTUnwrap(RegistrationLockPin("123456"))

        try await client.setRegistrationLock(pin: pin)

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "PUT")
        XCTAssertEqual(captured.url?.path(), "/v1/accounts/registration-lock")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(try String(data: XCTUnwrap(captured.httpBody), encoding: .utf8), #"{"pin":"123456"}"#)
    }

    func testClearingThePinDeletesWithNoBody() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)

        try await client.clearRegistrationLock()

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "DELETE")
        XCTAssertEqual(captured.url?.path(), "/v1/accounts/registration-lock")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertTrue(captured.httpBody?.isEmpty ?? true, "DELETE carried a body")
    }

    func testWithoutACredentialNothingIsSent() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204))
        let pin = try XCTUnwrap(RegistrationLockPin("123456"))

        do {
            try await client.setRegistrationLock(pin: pin)
            XCTFail("a device-auth route ran without a credential")
        } catch {
            XCTAssertEqual(error, .missingCredential)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }

    func testTheRequestNeverPrintsThePin() {
        let request = RegistrationLockRequest(pin: "123456")
        XCTAssertFalse(String(describing: request).contains("123456"))
        XCTAssertFalse(String(reflecting: request).contains("123456"))
        XCTAssertFalse("\(request)".contains("123456"))
    }
}
