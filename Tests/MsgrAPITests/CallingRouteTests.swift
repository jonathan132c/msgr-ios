import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-8.3-IOS: `GET /v1/calling/turn` (MSGR-8.1-SERVER) as the phone calls it — device-auth, the wire names verbatim,
/// and a value whose description never carries the TURN password.
final class CallingRouteTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    func testTurnCredentialsIsAnAuthenticatedGetDecodingTheServersShape() async throws {
        let json = #"{"username":"1800003600:a","password":"c2VjcmV0","ttl":3600,"#
            + #""uris":["turn:turn.example:3478?transport=udp","turns:turn.example:5349?transport=tcp"]}"#
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(json.utf8)),
            credential: credential
        )

        let turn = try await client.turnCredentials()

        XCTAssertEqual(turn, TurnCredentials(
            username: "1800003600:a",
            password: "c2VjcmV0",
            uris: ["turn:turn.example:3478?transport=udp", "turns:turn.example:5349?transport=tcp"],
            ttl: 3600
        ))
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "GET")
        XCTAssertEqual(captured.url?.path(), "/v1/calling/turn")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testTheDescriptionRedactsTheCredentials() {
        let turn = TurnCredentials(username: "1800003600:aci", password: "hunter2", uris: ["turn:x"], ttl: 60)

        for text in [String(describing: turn), String(reflecting: turn), "\(turn)"] {
            XCTAssertFalse(text.contains("hunter2"), "the TURN password reached a description")
            XCTAssertFalse(text.contains("aci"), "the TURN username reached a description")
        }
    }

    func testA401IsUnauthorizedNotCredentials() async {
        let (client, _) = StubURLProtocol.makeClient(responding: StubResponse(status: 401), credential: credential)

        do {
            _ = try await client.turnCredentials()
            XCTFail("a 401 produced credentials")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }
    }

    func testWithoutACredentialNothingIsSent() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200), credential: nil)

        do {
            _ = try await client.turnCredentials()
            XCTFail("credentials without a device credential")
        } catch {
            XCTAssertEqual(error, .missingCredential)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }
}
