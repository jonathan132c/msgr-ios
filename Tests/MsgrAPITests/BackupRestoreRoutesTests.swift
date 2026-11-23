import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-9.6-IOS at the wire: `GET /v1/backups/media/{mediaId}/download-url` is signed over the exact method, path and
/// empty body with the `X-Backup-*` headers and never carries `Authorization`; its body decodes exactly
/// msgr-1-12-server.yaml's `msgr-server-backups-media-download-url-response-v1` (`downloadUrl`, required, never null);
/// non-https URLs and non-UUID ids are refused; and the info response's archive URL is validated the same way.
final class BackupRestoreRoutesTests: XCTestCase {
    private static let mediaID = "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c"
    private static let mediaRoute = "GET /v1/backups/media/\(mediaID)/download-url"

    func testMediaDownloadURLIsSignedWithoutTheDeviceCredential() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.mediaRoute, .json(200, #"{"downloadUrl":"https://objects.test/m?sig=1"}"#))
        let signer = BackupLifecycleRoutesTests.RecordingSigner()

        let url = try await server.client.backupMediaDownloadURL(mediaId: Self.mediaID.uppercased(), signer: signer)

        XCTAssertEqual(url, URL(string: "https://objects.test/m?sig=1"))
        let request = try XCTUnwrap(server.requests(Self.mediaRoute).first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.signature), "c2ln")
        XCTAssertEqual(signer.calls, [.init(
            method: "GET", pathAndQuery: "/v1/backups/media/\(Self.mediaID)/download-url", body: Data()
        )])
    }

    func testMediaDownloadURLRefusesWhatTheContractDoesNot() async {
        let insecure = RouteStubURLProtocol.makeServer()
        insecure.on(Self.mediaRoute, .json(200, #"{"downloadUrl":"http://objects.test/m"}"#))
        await assertThrows(.insecureObjectURL) {
            _ = try await insecure.client.backupMediaDownloadURL(
                mediaId: Self.mediaID, signer: BackupLifecycleRoutesTests.RecordingSigner()
            )
        }
        let missing = RouteStubURLProtocol.makeServer()
        missing.on(Self.mediaRoute, .json(200, #"{"downloadUrl":null}"#))
        await assertThrows(.undecodableResponse(status: 200)) {
            _ = try await missing.client.backupMediaDownloadURL(
                mediaId: Self.mediaID, signer: BackupLifecycleRoutesTests.RecordingSigner()
            )
        }
        let gone = RouteStubURLProtocol.makeServer()
        gone.on(Self.mediaRoute, .json(404, "{}"))
        await assertThrows(.http(status: 404, body: Data("{}".utf8))) {
            _ = try await gone.client.backupMediaDownloadURL(
                mediaId: Self.mediaID, signer: BackupLifecycleRoutesTests.RecordingSigner()
            )
        }
        let unsent = RouteStubURLProtocol.makeServer()
        await assertThrows(.invalidAttachmentID) {
            _ = try await unsent.client.backupMediaDownloadURL(
                mediaId: "../info", signer: BackupLifecycleRoutesTests.RecordingSigner()
            )
        }
        XCTAssertTrue(unsent.requests.isEmpty)
    }

    func testTheArchiveDownloadURLIsAbsentBeforeTheFirstArchiveAndMustBeHttps() throws {
        let none = BackupInfoResponse(tier: .free, createdAt: "", lastUsedAt: "", mediaCount: 0, mediaBytes: 0)
        XCTAssertNil(try none.archiveDownloadURL())
        let https = BackupInfoResponse(
            tier: .free, createdAt: "", lastUsedAt: "", archiveDownloadUrl: "https://objects.test/a", mediaCount: 0,
            mediaBytes: 0
        )
        XCTAssertEqual(try https.archiveDownloadURL(), URL(string: "https://objects.test/a"))
        let http = BackupInfoResponse(
            tier: .free, createdAt: "", lastUsedAt: "", archiveDownloadUrl: "http://objects.test/a", mediaCount: 0,
            mediaBytes: 0
        )
        XCTAssertThrowsError(try http.archiveDownloadURL()) {
            XCTAssertEqual($0 as? MsgrAPIError, .insecureObjectURL)
        }
    }

    private func assertThrows(
        _ expected: MsgrAPIError, file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? MsgrAPIError, expected, file: file, line: line)
        }
    }
}
