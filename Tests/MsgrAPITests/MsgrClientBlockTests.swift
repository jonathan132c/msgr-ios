import Foundation
@testable import MsgrAPI
import MsgrCore
import XCTest

/// MSGR-5.7-IOS: the block routes (MSGR-2.5-SERVER). Block is a body-less `PUT /v1/accounts/blocks/{aci}`, Unblock a
/// body-less `DELETE` on the same path, the launch reconcile `GET /v1/accounts/blocks` → `{blocks: [aci, ...]}`; all
/// under device auth, the aci one percent-encoded segment.
final class MsgrClientBlockTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private let aci = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"

    func testBlockPutsTheAciWithNoBody() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)

        try await client.block(aci: aci)

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "PUT")
        XCTAssertEqual(captured.url?.path(), "/v1/accounts/blocks/\(aci)")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertTrue(captured.httpBody?.isEmpty ?? true, "PUT carried a body")
    }

    func testUnblockDeletesTheAci() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)

        try await client.unblock(aci: aci)

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "DELETE")
        XCTAssertEqual(captured.url?.path(), "/v1/accounts/blocks/\(aci)")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testTheBlockListIsReadFromTheBlocksField() async throws {
        let body = Data(#"{"blocks":["\#(aci)"]}"#.utf8)
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: body),
            credential: credential
        )

        let blocked = try await client.blockedAcis()

        XCTAssertEqual(blocked, [aci])
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "GET")
        XCTAssertEqual(captured.url?.path(), "/v1/accounts/blocks")
    }

    func testAnAciCannotEscapeItsSegment() throws {
        let client = try MsgrClient(baseURL: XCTUnwrap(URL(string: "https://example.test")), credential: credential)

        let request = try client.makeRequest(.put, ["accounts", "blocks", "../keys"], auth: .device)

        XCTAssertEqual(request.url?.absoluteString, "https://example.test/v1/accounts/blocks/..%2Fkeys")
    }

    func testWithoutACredentialNothingIsSent() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204))

        do {
            try await client.block(aci: aci)
            XCTFail("a device-auth route ran without a credential")
        } catch {
            XCTAssertEqual(error, .missingCredential)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }

    func testTheBlockListNeverPrintsAnAci() {
        let list = BlockList(blocks: [aci])
        XCTAssertFalse(String(describing: list).contains(aci))
        XCTAssertFalse(String(reflecting: list).contains(aci))
    }
}
