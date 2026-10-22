import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-8.5-IOS AC1 (wire half): the PushKit VoIP token goes to the SAME authenticated route as the APNs token —
/// `PUT /v1/accounts/push` — with `platform: "apns-voip"` (MSGR-8.1-SERVER), and no error description carries it.
final class PushTokenWireTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    func testAVoIPTokenIsPutToAccountsPushWithPlatformApnsVoIP() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)

        try await client.setPushToken(PushTokenRequest(platform: PushTokenRequest.apnsVoIP, token: "c0ffee"))

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "PUT")
        XCTAssertEqual(captured.url?.path(), "/v1/accounts/push")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertEqual(captured.httpBody, Data(#"{"platform":"apns-voip","token":"c0ffee"}"#.utf8))
    }

    func testThePlatformsAreTheServersStrings() {
        XCTAssertEqual(PushTokenRequest.apns, "apns")
        XCTAssertEqual(PushTokenRequest.apnsVoIP, "apns-voip")
        XCTAssertEqual(PushTokenRequest(token: "t").platform, "apns", "the APNs token's platform changed")
    }

    func testARefusedVoIPTokenUploadNeverCarriesTheTokenInItsError() async {
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 503, body: Data(#"{"error":{"code":"x"}}"#.utf8)),
            credential: credential
        )

        do throws(MsgrAPIError) {
            try await client.setPushToken(PushTokenRequest(platform: PushTokenRequest.apnsVoIP, token: "c0ffee"))
            XCTFail("expected a 503")
        } catch {
            XCTAssertFalse("\(error)".contains("c0ffee"))
            XCTAssertFalse(String(reflecting: error).contains("c0ffee"))
        }
    }
}
