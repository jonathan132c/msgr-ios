import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-9.4-IOS: `POST /v1/backups/upload-url` (MSGR-9.1-SERVER's archive route) — the exact signed body, no
/// device credential even on a client that holds one, the presigned target returned with its signed headers, an http
/// URL refused, and the server's tier cap / bad signature surfaced as distinct errors.
final class BackupArchiveRoutesTests: XCTestCase {
    private static let route = "POST /v1/backups/upload-url"

    /// One call the signer saw.
    private struct Signed {
        let method: String
        let pathAndQuery: String
        let body: Data
    }

    /// Records what it signed and answers fixed headers.
    private final class Signer: BackupRequestSigning, @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [Signed] = []

        var seen: [Signed] {
            lock.withLock { calls }
        }

        func signedHeaders(method: String, pathAndQuery: String, body: Data) throws -> [String: String] {
            lock.withLock { calls.append(Signed(method: method, pathAndQuery: pathAndQuery, body: body)) }
            return [BackupHeader.id: "aWQ=", BackupHeader.timestamp: "1", BackupHeader.signature: "c2ln"]
        }
    }

    private static func server() -> RouteStubURLProtocol.Server {
        RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: "00000000-0000-4000-8000-000000000001", deviceId: 1, password: "pw")
        )
    }

    func testTheRequestIsTheSignedContentLengthAndTheTargetIsThePresignedPut() async throws {
        let server = Self.server()
        server.on(
            Self.route,
            .json(200, #"{"uploadUrl":"https://objects.test/a?sig=x","uploadHeaders":{"content-length":"4096"}}"#)
        )
        let signer = Signer()

        let target = try await server.client.requestBackupUpload(contentLength: 4096, signer: signer)

        XCTAssertEqual(target, try BackupUploadTarget(
            url: XCTUnwrap(URL(string: "https://objects.test/a?sig=x")),
            headers: ["content-length": "4096"]
        ))
        let request = try XCTUnwrap(server.requests(Self.route).first)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "a backup is not tied to the account")
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.signature), "c2ln")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(String(data: body, encoding: .utf8), #"{"contentLength":4096}"#)
        let call = try XCTUnwrap(signer.seen.first)
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.pathAndQuery, "/v1/backups/upload-url")
        XCTAssertEqual(call.body, body, "the signature covers the exact body sent")
    }

    func testAnInsecureUploadURLIsRefusedAndAnAuthorizationHeaderIsDropped() async throws {
        let server = Self.server()
        server.on(Self.route, .json(200, #"{"uploadUrl":"http://objects.test/a","uploadHeaders":{}}"#))
        do {
            _ = try await server.client.requestBackupUpload(contentLength: 1, signer: Signer())
            XCTFail("an http upload URL must be refused")
        } catch {
            XCTAssertEqual(error, .insecureObjectURL)
        }

        let other = Self.server()
        other.on(
            Self.route,
            .json(200, #"{"uploadUrl":"https://o.test/a","uploadHeaders":{"Authorization":"x","content-length":"1"}}"#)
        )
        let target = try await other.client.requestBackupUpload(contentLength: 1, signer: Signer())
        XCTAssertEqual(target.headers, ["content-length": "1"])
    }

    func testTheTierCapAndABadSignatureAreDistinctErrors() async throws {
        let capped = Self.server()
        capped.on(Self.route, .json(413, #"{"error":{"code":"PAYLOAD_TOO_LARGE","message":"m","requestId":"r"}}"#))
        do {
            _ = try await capped.client.requestBackupUpload(contentLength: 1, signer: Signer())
            XCTFail("413 must throw")
        } catch {
            guard case .http(status: 413, body: _) = error else { return XCTFail("expected 413, got \(error)") }
        }

        let unsigned = Self.server()
        unsigned.on(Self.route, .json(401, #"{"error":{"code":"UNAUTHORIZED","message":"m","requestId":"r"}}"#))
        do {
            _ = try await unsigned.client.requestBackupUpload(contentLength: 1, signer: Signer())
            XCTFail("401 must throw")
        } catch {
            XCTAssertEqual(error, .unauthorized)
        }
    }
}
