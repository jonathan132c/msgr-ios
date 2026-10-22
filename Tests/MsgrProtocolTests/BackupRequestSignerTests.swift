import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrProtocol
import XCTest

/// MSGR-9.3-IOS: every backup request after `PUT /backups/auth` carries the contract's signed headers over the exact
/// canonical string MSGR-9.1-SERVER recomputes (docs/secure-backups.md).
final class BackupRequestSignerTests: XCTestCase {
    private static let emptyBodyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    func testTheCanonicalStringIsMethodPathTimestampAndLowercaseHexBodyHash() {
        let empty = BackupRequestSigner.canonicalString(
            method: "put",
            pathAndQuery: "/v1/backups/archive?part=1",
            timestamp: 1_700_000_000_000,
            body: Data()
        )
        XCTAssertEqual(
            String(bytes: empty, encoding: .utf8),
            "PUT\n/v1/backups/archive?part=1\n1700000000000\n\(Self.emptyBodyHash)"
        )
        let body = BackupRequestSigner.canonicalString(
            method: "POST",
            pathAndQuery: "/v1/backups/upload-url",
            timestamp: 42,
            body: Data("abc".utf8)
        )
        XCTAssertEqual(
            String(bytes: body, encoding: .utf8),
            "POST\n/v1/backups/upload-url\n42\nba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testTheDocumentedCanonicalExampleMatches() throws {
        let doc = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/secure-backups.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        let expected = "PUT\n/v1/backups/archive?part=1\n1700000000000\n\(Self.emptyBodyHash)"
        XCTAssertTrue(text.contains("```\n\(expected)\n```"), "docs/secure-backups.md lost its canonical example")
    }

    func testTheHeadersCarryTheBackupIdTheInjectedTimestampAndAVerifyingSignature() throws {
        let keys = try BackupKeys(recoveryKey: BackupKeysVectorTests.vectorKey())
        let signer = BackupRequestSigner(keys: keys, now: { 1_700_000_000_123 })
        let body = Data(#"{"contentLength":5}"#.utf8)
        let headers = try signer.signedHeaders(method: "POST", pathAndQuery: "/v1/backups/upload-url", body: body)

        XCTAssertEqual(Set(headers.keys), [BackupHeader.id, BackupHeader.timestamp, BackupHeader.signature])
        XCTAssertEqual(headers[BackupHeader.id], keys.backupId.base64EncodedString())
        XCTAssertEqual(headers[BackupHeader.timestamp], "1700000000123")
        let signature = try XCTUnwrap(headers[BackupHeader.signature].flatMap { Data(base64Encoded: $0) })
        XCTAssertEqual(signature.count, 64)

        let publicKey = try PublicKey(keys.authPublicKey)
        let message = BackupRequestSigner.canonicalString(
            method: "POST",
            pathAndQuery: "/v1/backups/upload-url",
            timestamp: 1_700_000_000_123,
            body: body
        )
        XCTAssertTrue(try publicKey.verifySignature(message: message, signature: signature))
        // A different body, path or timestamp does not verify: the signature covers all three.
        let tampered = [
            Self.canonical("/v1/backups/upload-url", 1_700_000_000_123, Data()),
            Self.canonical("/v1/backups/info", 1_700_000_000_123, body),
            Self.canonical("/v1/backups/upload-url", 1_700_000_000_124, body),
        ]
        for other in tampered {
            XCTAssertFalse(try publicKey.verifySignature(message: other, signature: signature))
        }
    }

    private static func canonical(_ path: String, _ timestamp: Int64, _ body: Data) -> Data {
        BackupRequestSigner.canonicalString(method: "POST", pathAndQuery: path, timestamp: timestamp, body: body)
    }
}
