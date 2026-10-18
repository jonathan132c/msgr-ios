import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-7.3-IOS: the linked-device routes of MSGR-7.1-SERVER as the phone calls them — `GET /v1/devices`,
/// `DELETE /v1/devices/{id}`, `POST /v1/devices/link-code` and `PUT /v1/provisioning/{address}` — all device-auth, with
/// the wire names verbatim and the 16 KiB provisioning ceiling enforced before anything is sent.
final class DeviceRoutesTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")

    func testListDevicesDecodesTheServersShape() async throws {
        let json = #"{"devices":[{"deviceId":1,"name":"iPhone","created":1700000000000,"lastSeen":1700000100000},"#
            + #"{"deviceId":3,"name":null,"created":1700000200000,"lastSeen":1700000300000}]}"#
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(json.utf8)),
            credential: credential
        )

        let list = try await client.listDevices()

        XCTAssertEqual(list.devices, [
            LinkedDevice(deviceId: 1, name: "iPhone", created: 1_700_000_000_000, lastSeen: 1_700_000_100_000),
            LinkedDevice(deviceId: 3, name: nil, created: 1_700_000_200_000, lastSeen: 1_700_000_300_000),
        ])
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "GET")
        XCTAssertEqual(captured.url?.path(), "/v1/devices")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testUnlinkDeletesTheOneDeviceWithNoBody() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)

        try await client.unlinkDevice(id: 3)

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "DELETE")
        XCTAssertEqual(captured.url?.path(), "/v1/devices/3")
        XCTAssertTrue(captured.httpBody?.isEmpty ?? true, "DELETE carried a body")
    }

    func testLinkCodeIsAnAuthenticatedPost() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"linkCode":"L"}"#.utf8)),
            credential: credential
        )

        let response = try await client.createLinkCode()

        XCTAssertEqual(response.linkCode, "L")
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "POST")
        XCTAssertEqual(captured.url?.path(), "/v1/devices/link-code")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    /// A 409 on link-code is not a device-list mismatch: it stays `.http(409)` for the caller to read as the limit.
    func testA409OnLinkCodeIsNotADeviceMismatch() async throws {
        let body = Data(#"{"error":{"code":"DEVICE_LIMIT","message":"m","requestId":"r"}}"#.utf8)
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 409, body: body),
            credential: credential
        )

        do {
            _ = try await client.createLinkCode()
            XCTFail("a 409 was accepted")
        } catch {
            XCTAssertEqual(error, .http(status: 409, body: body))
            XCTAssertEqual(error.serverErrorCode, "DEVICE_LIMIT")
        }
    }

    func testProvisioningBodyHasTheContractsFieldsAsStandardBase64() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let envelope = ProvisioningEnvelopeBody(
            ephemeralPublicKey: Data(repeating: 0x05, count: 33),
            nonce: Data(repeating: 0x33, count: 12),
            ciphertext: Data(repeating: 0xFB, count: 20)
        )

        try await client.sendProvisioningEnvelope(envelope, to: "abc")

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "PUT")
        XCTAssertEqual(captured.url?.path(), "/v1/provisioning/abc")
        XCTAssertEqual(captured.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(captured.httpBody)) as? [String: String])
        XCTAssertEqual(Set(json.keys), ["ephemeralPublicKey", "nonce", "ciphertext"])
        XCTAssertEqual(json["ephemeralPublicKey"]?.count, 44, "33 bytes is 44 base64 characters")
        XCTAssertEqual(json["nonce"], "MzMzMzMzMzMzMzMz")
        XCTAssertEqual(json["ciphertext"].flatMap { Data(base64Encoded: $0) }, envelope.ciphertext)
    }

    func testAnOversizedProvisioningBodyIsRefusedBeforeAnyRequest() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let envelope = ProvisioningEnvelopeBody(
            ephemeralPublicKey: Data(repeating: 0x05, count: 33),
            nonce: Data(repeating: 0x33, count: 12),
            ciphertext: Data(repeating: 0, count: 12 * 1024)
        )

        do {
            try await client.sendProvisioningEnvelope(envelope, to: "abc")
            XCTFail("a body over 16 KiB was sent")
        } catch {
            XCTAssertEqual(error, .http(status: 413, body: Data()))
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }

    func testTheAddressIsOneEscapedPathSegment() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 204), credential: credential)
        let envelope = ProvisioningEnvelopeBody(
            ephemeralPublicKey: Data(count: 33),
            nonce: Data(count: 12),
            ciphertext: Data(count: 16)
        )

        try await client.sendProvisioningEnvelope(envelope, to: "../devices")

        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(
            captured.url?.path(percentEncoded: true),
            "/v1/provisioning/..%2Fdevices",
            "the address escaped its segment"
        )
    }

    func testWithoutACredentialNoDeviceRouteSends() async throws {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200))

        do {
            _ = try await client.listDevices()
            XCTFail("a device-auth route ran without a credential")
        } catch {
            XCTAssertEqual(error, .missingCredential)
        }
        XCTAssertTrue(StubURLProtocol.requests(host: host).isEmpty)
    }
}
