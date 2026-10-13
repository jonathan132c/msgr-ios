import Foundation
@testable import MsgrAPI
import XCTest

final class MsgrClientAuthTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    func testAuthorizationHeaderValueIsBasicOfAciDotDeviceIdColonPassword() {
        XCTAssertEqual(credential.authorizationHeaderValue, "Basic QS4xOnA=")
    }

    func testBodylessDeviceAuthRequestCarriesBasicAuthWithoutContentType() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"oneTime":3,"pqOneTime":4}"#.utf8)),
            credential: credential
        )

        let count = try await client.preKeyCount()

        XCTAssertEqual(count, PreKeyCount(oneTime: 3, pqOneTime: 4))
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertNil(captured.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertEqual(captured.httpMethod, "GET")
        XCTAssertEqual(captured.url?.path(), "/v1/keys/count")
    }

    func testEveryDeviceAuthRouteCarriesBasicAuthAndContentTypeOnlyWithBody() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200), credential: credential)
        let key = SignedPreKey(keyId: 1, publicKey: Data([5]), signature: Data([6]))

        try await client.uploadPreKeys(
            PreKeyUpload(
                identityKey: Data([5]),
                signedPreKey: key,
                pqLastResortPreKey: key,
                oneTimePreKeys: [],
                pqOneTimePreKeys: []
            )
        )
        try await client.sendMessages(to: "A", batch: OutgoingMessageBatch(timestamp: 1, messages: []))
        try await client.acknowledgeMessage(guid: "g")
        try await client.setPushToken(PushTokenRequest(token: "t"))
        try await client.clearPushToken()
        try await client.confirmUsername(reservationToken: "r")
        try await client.deleteUsername()

        let captured = StubURLProtocol.requests(host: host)
        XCTAssertEqual(captured.count, 7)
        for request in captured {
            let route = "\(request.httpMethod ?? "?") \(request.url?.path() ?? "?")"
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=", route)
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Content-Type"),
                request.httpBody == nil ? nil : "application/json", route
            )
        }
    }

    func testUnauthenticatedRouteNeverCarriesAuthorizationEvenWithACredential() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"sessionId":"s","nextCodeAt":1700000000123}"#.utf8)),
            credential: credential
        )

        let session = try await client.createRegistrationSession(number: "+15550001111")

        XCTAssertEqual(session, RegistrationSession(sessionId: "s", nextCodeAt: 1_700_000_000_123))
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertNil(captured.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(captured.httpMethod, "POST")
        XCTAssertEqual(captured.url?.path(), "/v1/registration/session")
        XCTAssertEqual(captured.httpBody, Data(#"{"number":"+15550001111"}"#.utf8))
    }

    func testDeviceAuthRouteWithoutCredentialThrowsAndSendsNothing() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200))

        do throws(MsgrAPIError) {
            _ = try await client.preKeyCount()
            XCTFail("expected missingCredential")
        } catch {
            XCTAssertEqual(error, .missingCredential)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }

    func testPathSegmentsArePercentEncodedSoAnIdCannotReachAnotherRoute() throws {
        let client = try MsgrClient(baseURL: XCTUnwrap(URL(string: "https://example.test")), credential: credential)

        let request = try client.makeRequest(.delete, ["messages", "../accounts/username"], auth: .device)

        XCTAssertEqual(request.url?.absoluteString, "https://example.test/v1/messages/..%2Faccounts%2Fusername")
    }

    func testCredentialDescriptionIsRedacted() {
        XCTAssertFalse("\(credential)".contains("p"))
        XCTAssertFalse(String(reflecting: credential).contains("A."))
    }

    /// MSGR-4.7-IOS: the live-delivery upgrade request is `wss://host/v1/websocket` with the device Basic header.
    func testWebSocketRequestIsWssV1WebsocketWithBasicAuth() throws {
        let client = try MsgrClient(baseURL: XCTUnwrap(URL(string: "https://chat.example")), credential: credential)

        let request = try client.webSocketRequest()

        XCTAssertEqual(request.url?.absoluteString, "wss://chat.example/v1/websocket")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testWebSocketRequestUsesWsOnlyForAnHttpBaseAndNeedsACredential() throws {
        let loopback = try MsgrClient(baseURL: XCTUnwrap(URL(string: "http://127.0.0.1:8080")), credential: credential)
        XCTAssertEqual(try loopback.webSocketRequest().url?.absoluteString, "ws://127.0.0.1:8080/v1/websocket")

        let anonymous = try MsgrClient(baseURL: XCTUnwrap(URL(string: "https://chat.example")))
        XCTAssertThrowsError(try anonymous.webSocketRequest()) { error in
            XCTAssertEqual(error as? MsgrAPIError, .missingCredential)
        }
    }
}
