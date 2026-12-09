import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-32.2-IOS: the NEW device's side of MSGR-7.1-SERVER — `PUT /v1/devices/link` (unauthenticated, the server's
/// `LinkBody` names verbatim, 409 / 410 left as `.http` for the caller) and the provisioning socket
/// (`WS /v1/provisioning/address`): the strict address and envelope frames, and 4408 (expired) kept apart from any
/// other close and from a dropped connection.
final class DeviceLinkRouteTests: XCTestCase {
    private static let address = "AbCdEfGhIjKlMnOpQrSt_-"
    private static let envelopeJSON = #"{"ephemeralPublicKey":"BRERERERERERERERERERERERERERERERERERERERERER","#
        + #""nonce":"MzMzMzMzMzMzMzMz","ciphertext":"+/v7+/v7+/v7+/v7+/v7+/v7+/s="}"#

    // MARK: - PUT /v1/devices/link

    func testLinkDeviceIsAnUnauthenticatedPutWithTheServersFieldNames() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"aci":"A","deviceId":3}"#.utf8)),
            credential: DeviceCredential(aci: "x", deviceId: 1, password: "p")
        )
        let request = LinkDeviceRequest(
            linkCode: "C", registrationId: 42, device: LinkDeviceRequest.Device(name: "N", password: "P")
        )

        let response = try await client.linkDevice(request)

        XCTAssertEqual(response, LinkDeviceResponse(aci: "A", deviceId: 3))
        let captured = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(captured.httpMethod, "PUT")
        XCTAssertEqual(captured.url?.path(), "/v1/devices/link")
        XCTAssertNil(captured.value(forHTTPHeaderField: "Authorization"), "the new device has no credential to send")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(captured.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["linkCode", "registrationId", "device"])
        XCTAssertEqual(json["linkCode"] as? String, "C")
        XCTAssertEqual(json["registrationId"] as? Int, 42)
        XCTAssertEqual(json["device"] as? [String: String], ["name": "N", "password": "P"])
        XCTAssertEqual(String(describing: request), "LinkDeviceRequest(<redacted>)")
    }

    /// The nested device carries the long-lived password, so it is redacted like its parent — and `dump`, which walks
    /// the mirror rather than `description`, prints neither the password nor the link code.
    func testTheLinkRequestAndItsDeviceNeverPrintTheirSecrets() {
        let secret = "s3cr3t-basic-auth-password-44-characters-long"
        let device = LinkDeviceRequest.Device(name: "N", password: secret)
        let request = LinkDeviceRequest(linkCode: "LINK-CODE-SECRET", registrationId: 42, device: device)
        XCTAssertEqual(String(describing: device), "Device(<redacted>)")
        XCTAssertEqual(String(reflecting: device), "Device(<redacted>)")
        var dumped = ""
        dump(request, to: &dumped)
        dump(device, to: &dumped)
        XCTAssertFalse(dumped.contains(secret), dumped)
        XCTAssertFalse(dumped.contains("LINK-CODE-SECRET"), dumped)
    }

    func testTheDeviceLimitAndASpentCodeStayHTTPErrorsForTheCaller() async {
        for (status, code) in [(409, "DEVICE_LIMIT"), (410, "LINK_CODE_USED"), (410, "LINK_CODE_EXPIRED")] {
            let body = Data(#"{"error":{"code":"\#(code)","message":"m","requestId":"r"}}"#.utf8)
            let (client, _) = StubURLProtocol.makeClient(responding: StubResponse(status: status, body: body))
            do {
                _ = try await client.linkDevice(LinkDeviceRequest(
                    linkCode: "C", registrationId: 1, device: LinkDeviceRequest.Device(name: "", password: "p")
                ))
                XCTFail("\(status) was accepted")
            } catch {
                XCTAssertEqual(error, .http(status: status, body: body))
                XCTAssertEqual(error.serverErrorCode, code)
            }
        }
    }

    func testTheProvisioningSocketIsAnUnauthenticatedWssUpgrade() throws {
        let client = try MsgrClient(
            baseURL: XCTUnwrap(URL(string: "https://relay.example")),
            credential: DeviceCredential(aci: "x", deviceId: 1, password: "p")
        )
        let request = try client.provisioningSocketRequest()
        XCTAssertEqual(request.url?.absoluteString, "wss://relay.example/v1/provisioning/address")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    // MARK: - The provisioning socket's frames

    func testTheAddressThenTheEnvelopeAreDecodedStrictly() async throws {
        let connection = FrameConnection([.text(#"{"address":"\#(Self.address)"}"#), .text(Self.envelopeJSON)])
        let socket = try await ProvisioningSocket.open(client: Self.client, connector: FrameConnector(connection))

        XCTAssertEqual(socket.address, Self.address)
        let body = try await socket.envelope()
        XCTAssertEqual(body.ephemeralPublicKey, Data([0x05] + Array(repeating: 0x11, count: 32)))
        XCTAssertEqual(body.nonce, Data(repeating: 0x33, count: 12))
        XCTAssertEqual(body.ciphertext.count, 20)
        socket.cancel()
        XCTAssertEqual(connection.cancelCodes, [1000], "the explicit stop closes with 1000")
    }

    func testAnOffContractAddressFrameIsRefusedAndTheSocketCancelled() async {
        for frame in [
            #"{"address":"short"}"#,
            #"{"address":"\#(Self.address)","extra":1}"#,
            #"{"address":"AbCdEfGhIjKlMnOpQrSt+/"}"#,
            #"["\#(Self.address)"]"#,
        ] {
            let connection = FrameConnection([.text(frame)])
            await assertOpenFails(connection, with: .malformed, frame)
            XCTAssertEqual(connection.cancelCodes, [1000], frame)
        }
    }

    func testAnOffContractEnvelopeFrameIsRefused() async throws {
        let oversized = #"{"ephemeralPublicKey":"BQ==","nonce":"MzMzMzMzMzMzMzMz","ciphertext":""#
            + String(repeating: "A", count: 16 * 1024) + #""}"#
        for frame in [
            #"{"ephemeralPublicKey":"BQ==","nonce":"MzMzMzMzMzMzMzMz"}"#,
            #"{"ephemeralPublicKey":"BQ==","nonce":"MzMz","ciphertext":"+/v7+/v7+/v7+/v7+/v7+/v7+/s="}"#,
            #"{"ephemeralPublicKey":"BQ","nonce":"MzMzMzMzMzMzMzMz","ciphertext":"+/v7+/v7+/v7+/v7+/v7+/v7+/s="}"#,
            #"{"ephemeralPublicKey":"BQ==","nonce":"MzMzMzMzMzMzMzMz","ciphertext":"+/v7+/v7+/v7+/v7+/v7+w=="}"#,
            #"{"ephemeralPublicKey":null,"nonce":"MzMzMzMzMzMzMzMz","ciphertext":"+/v7+/v7+/v7+/v7+/v7+/v7+/s="}"#,
            oversized,
        ] {
            let connection = FrameConnection([.text(#"{"address":"\#(Self.address)"}"#), .text(frame)])
            let socket = try await ProvisioningSocket.open(client: Self.client, connector: FrameConnector(connection))
            do {
                _ = try await socket.envelope()
                XCTFail("an off-contract envelope frame was accepted: \(frame.prefix(80))")
            } catch {
                XCTAssertEqual(error, .malformed)
            }
        }
    }

    /// The timer expiry (4408) is not the same as any other close, nor as a dropped connection.
    func testTheCloseCodesAreKeptApart() async throws {
        for (frame, failure) in [
            (WebSocketFrame.closed(code: 4408), ProvisioningSocketFailure.expired),
            (.closed(code: 1000), .closed),
            (.closed(code: 1011), .closed),
            (.closed(code: nil), .network),
        ] {
            let connection = FrameConnection([.text(#"{"address":"\#(Self.address)"}"#), frame])
            let socket = try await ProvisioningSocket.open(client: Self.client, connector: FrameConnector(connection))
            do {
                _ = try await socket.envelope()
                XCTFail("\(frame) delivered an envelope")
            } catch {
                XCTAssertEqual(error, failure, "\(frame)")
            }
            let early = FrameConnection([frame])
            await assertOpenFails(early, with: failure, "\(frame) before the address")
            // No socket is built on this path, so `open` itself must release the per-attempt URLSession.
            XCTAssertEqual(early.cancelCodes, [1000], "\(frame) before the address cancels the connection")
        }
    }

    func testAFailedUpgradeIsANetworkFailure() async {
        do {
            _ = try await ProvisioningSocket.open(client: Self.client, connector: FrameConnector(nil))
            XCTFail("a failed upgrade opened")
        } catch {
            XCTAssertEqual(error, .network)
        }
    }

    // MARK: - Helpers

    private static var client: MsgrClient {
        guard let url = URL(string: "https://relay.example") else { preconditionFailure("url") }
        return MsgrClient(baseURL: url)
    }

    private func assertOpenFails(
        _ connection: FrameConnection,
        with failure: ProvisioningSocketFailure,
        _ message: String,
        line: UInt = #line
    ) async {
        do {
            _ = try await ProvisioningSocket.open(client: Self.client, connector: FrameConnector(connection))
            XCTFail("opened: \(message)", line: line)
        } catch {
            XCTAssertEqual(error, failure, message, line: line)
        }
    }
}

/// Plays back `frames`, then reports an abnormal close; records the close codes it was cancelled with.
private final class FrameConnection: WebSocketConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [WebSocketFrame]
    private var codes: [Int] = []

    init(_ frames: [WebSocketFrame]) {
        self.frames = frames
    }

    var cancelCodes: [Int] {
        lock.withLock { codes }
    }

    func receive() async -> WebSocketFrame {
        lock.withLock { frames.isEmpty ? .closed(code: nil) : frames.removeFirst() }
    }

    func send(text _: String) async throws {}

    func sendPing() async throws {}

    func cancel(code: Int) {
        lock.withLock { codes.append(code) }
    }
}

/// Hands out its one connection and records the upgrade request; with none, the upgrade fails.
private final class FrameConnector: WebSocketConnecting, @unchecked Sendable {
    private let connection: FrameConnection?

    init(_ connection: FrameConnection?) {
        self.connection = connection
    }

    func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
        guard let connection else { throw URLError(.cannotConnectToHost) }
        XCTAssertEqual(request.url?.path(), "/v1/provisioning/address")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        return connection
    }
}
