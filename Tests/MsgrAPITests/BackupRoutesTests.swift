import Foundation
@testable import MsgrAPI
import XCTest

/// One `signedHeaders` call a `RecordingBackupSigner` saw.
private struct SignedCall {
    let method: String
    let pathAndQuery: String
    let body: Data
}

/// The calls a `RecordingBackupSigner` saw, in order.
private final class SignedCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [SignedCall] = []

    func append(_ call: SignedCall) {
        lock.withLock { calls.append(call) }
    }

    var all: [SignedCall] {
        lock.withLock { calls }
    }
}

/// Records what it is asked to sign and answers fixed headers (or throws when `fails`).
private struct RecordingBackupSigner: BackupRequestSigning {
    let fails: Bool
    let seen = SignedCalls()

    func signedHeaders(method: String, pathAndQuery: String, body: Data) throws -> [String: String] {
        seen.append(SignedCall(method: method, pathAndQuery: pathAndQuery, body: body))
        guard !fails else { throw URLError(.userAuthenticationRequired) }
        return [BackupHeader.id: "aWQ=", BackupHeader.timestamp: "1", BackupHeader.signature: "c2ln"]
    }
}

/// MSGR-9.3-IOS: the secure-backup routes' request shapes (docs/secure-backups.md), built without a network.
final class BackupRoutesTests: XCTestCase {
    private typealias RecordingSigner = RecordingBackupSigner

    private static let credential = DeviceCredential(
        aci: "00000000-0000-4000-8000-000000000001",
        deviceId: 1,
        password: "pw"
    )

    private static func client() throws -> MsgrClient {
        try MsgrClient(baseURL: XCTUnwrap(URL(string: "https://msgr.example")), credential: credential)
    }

    func testTheAuthBodyIsTheStandardBase64PublicKeyAlone() throws {
        let key = Data([0x05] + Array(repeating: 0xAB, count: 32))
        let encoded = try MsgrWire.makeEncoder().encode(SetBackupAuthRequest(publicKey: key))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: String])
        XCTAssertEqual(object, ["publicKey": key.base64EncodedString()])
        XCTAssertEqual(object["publicKey"]?.count, 44)
    }

    func testASignedRequestCarriesTheSignersHeadersAndNeverTheDeviceCredential() throws {
        let signer = RecordingSigner(fails: false)
        let body = Data(#"{"contentLength":5}"#.utf8)
        let request = try Self.client().signedBackupRequest(
            .post,
            ["backups", "upload-url"],
            query: [URLQueryItem(name: "part", value: "1")],
            body: body,
            signer: signer
        )
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.httpBody, body)
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.id), "aWQ=")
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.timestamp), "1")
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.signature), "c2ln")
        let call = try XCTUnwrap(signer.seen.all.first)
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.pathAndQuery, "/v1/backups/upload-url?part=1", "the path and query exactly as sent")
        XCTAssertEqual(call.body, body)
    }

    func testABodylessRequestIsSignedOverAnEmptyBody() throws {
        let signer = RecordingSigner(fails: false)
        _ = try Self.client().signedBackupRequest(.get, ["backups", "info"], signer: signer)
        let call = try XCTUnwrap(signer.seen.all.first)
        XCTAssertEqual(call.pathAndQuery, "/v1/backups/info")
        XCTAssertEqual(call.body, Data())
    }

    func testASignerFailureSendsNothing() throws {
        XCTAssertThrowsError(try Self.client().signedBackupRequest(
            .delete,
            ["backups"],
            signer: RecordingSigner(fails: true)
        )) { error in
            guard case .missingCredential? = error as? MsgrAPIError else {
                return XCTFail("expected .missingCredential, got \(error)")
            }
        }
    }
}
