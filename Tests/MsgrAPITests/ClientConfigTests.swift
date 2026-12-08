import Foundation
@testable import MsgrAPI
import MsgrCore
import XCTest

/// MSGR-31.6-IOS: the client-config route (MSGR-31.1-SERVER) — `GET /v1/config` under device auth, answering exactly
/// `{media: {hdDefault}}`; a failure surfaces as the usual `MsgrAPIError`, so the shell keeps its cached default.
final class ClientConfigTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    func testTheConfigIsAnAuthenticatedGetOfV1Config() async throws {
        let body = Data(#"{"media":{"hdDefault":true}}"#.utf8)
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: body), credential: credential
        )

        let config = try await client.clientConfig()

        XCTAssertEqual(config, ClientConfig(media: .init(hdDefault: true)))
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "GET")
        XCTAssertEqual(captured.url?.path(), "/v1/config")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testHDDefaultFalseDecodesAndUnknownKeysAreIgnored() async throws {
        let body = Data(#"{"media":{"hdDefault":false,"later":1},"other":{}}"#.utf8)
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: body), credential: credential
        )

        let config = try await client.clientConfig()

        XCTAssertFalse(config.media.hdDefault)
    }

    func testAServerErrorThrows() async {
        let (client, _) = StubURLProtocol.makeClient(responding: StubResponse(status: 503), credential: credential)

        do {
            _ = try await client.clientConfig()
            XCTFail("a 503 read as a config")
        } catch {
            guard case .http(status: 503, body: _) = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testAMissingFieldIsUndecodable() async {
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"media":{}}"#.utf8)), credential: credential
        )

        do {
            _ = try await client.clientConfig()
            XCTFail("a config without hdDefault decoded")
        } catch {
            XCTAssertEqual(error, .undecodableResponse(status: 200))
        }
    }

    func testWithoutACredentialNothingIsSent() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200))

        do {
            _ = try await client.clientConfig()
            XCTFail("a device-auth route ran without a credential")
        } catch {
            XCTAssertEqual(error, .missingCredential)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }
}
