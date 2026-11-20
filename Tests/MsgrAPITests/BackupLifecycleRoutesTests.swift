import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-9.7-IOS AC3 / AC4 / AC6 at the wire: `GET /v1/backups/info` and `DELETE /v1/backups` are signed over the exact
/// method, path and (empty) body with the `X-Backup-*` headers and NEVER carry `Authorization`; the info response
/// decodes exactly msgr-1-12-server.yaml's `msgr-server-backups-info-response-v1` (three optional fields omitted
/// until an archive exists, `tier` limited to free / paid) and its `archiveUpdatedAt` is the verified backup time.
final class BackupLifecycleRoutesTests: XCTestCase {
    private static let infoRoute = "GET /v1/backups/info"
    private static let deleteRoute = "DELETE /v1/backups"

    /// Records what it was asked to sign and answers fixed headers.
    struct SignedCall: Equatable {
        let method: String
        let pathAndQuery: String
        let body: Data
    }

    final class RecordingSigner: BackupRequestSigning, @unchecked Sendable {
        private let lock = NSLock()
        private var signed: [SignedCall] = []

        var calls: [SignedCall] {
            lock.withLock { signed }
        }

        func signedHeaders(method: String, pathAndQuery: String, body: Data) throws -> [String: String] {
            let call = SignedCall(method: method, pathAndQuery: pathAndQuery, body: body)
            lock.withLock { signed.append(call) }
            return [BackupHeader.id: "aWQ=", BackupHeader.timestamp: "1760000000000", BackupHeader.signature: "c2ln"]
        }
    }

    private static let fullInfo = #"{"tier":"paid","createdAt":"2026-10-01T08:00:00.000Z","#
        + #""lastUsedAt":"2026-10-12T09:00:00.000Z","archiveBytes":4096,"#
        + #""archiveUpdatedAt":"2026-10-12T09:00:00.000Z","archiveDownloadUrl":"https://objects.test/a?sig=1","#
        + #""mediaCount":2,"mediaBytes":8192}"#

    func testInfoIsSignedWithoutTheDeviceCredentialAndDecodesEveryField() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.infoRoute, .json(200, Self.fullInfo))
        let signer = RecordingSigner()

        let info = try await server.client.backupInfo(signer: signer)

        XCTAssertEqual(info, BackupInfoResponse(
            tier: .paid, createdAt: "2026-10-01T08:00:00.000Z", lastUsedAt: "2026-10-12T09:00:00.000Z",
            archiveBytes: 4096, archiveUpdatedAt: "2026-10-12T09:00:00.000Z",
            archiveDownloadUrl: "https://objects.test/a?sig=1", mediaCount: 2, mediaBytes: 8192
        ))
        XCTAssertEqual(info.archiveUpdatedDate, Date(timeIntervalSince1970: 1_791_795_600))
        let request = try XCTUnwrap(server.requests(Self.infoRoute).first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.signature), "c2ln")
        XCTAssertEqual(signer.calls.map(\.method), ["GET"])
        XCTAssertEqual(signer.calls.map(\.pathAndQuery), ["/v1/backups/info"])
        XCTAssertEqual(signer.calls.map(\.body), [Data()])
    }

    func testInfoBeforeTheFirstArchiveOmitsTheOptionalFields() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.infoRoute, .json(
            200,
            #"{"tier":"free","createdAt":"2026-10-01T08:00:00.000Z","#
                + #""lastUsedAt":"2026-10-01T08:00:00Z","mediaCount":0,"mediaBytes":0}"#
        ))
        let info = try await server.client.backupInfo(signer: RecordingSigner())
        XCTAssertNil(info.archiveBytes)
        XCTAssertNil(info.archiveUpdatedAt)
        XCTAssertNil(info.archiveDownloadUrl)
        XCTAssertNil(info.archiveUpdatedDate, "no archive yet: no verified backup time")
    }

    func testInfoRefusesAnUnknownTierOrAMissingRequiredField() async throws {
        for body in [
            Self.fullInfo.replacingOccurrences(of: #""paid""#, with: #""trial""#),
            Self.fullInfo.replacingOccurrences(of: #""mediaCount":2,"#, with: ""),
        ] {
            let server = RouteStubURLProtocol.makeServer()
            server.on(Self.infoRoute, .json(200, body))
            do {
                _ = try await server.client.backupInfo(signer: RecordingSigner())
                XCTFail("an off-contract body must not decode")
            } catch {
                XCTAssertEqual(error, .undecodableResponse(status: 200))
            }
        }
    }

    func testDeleteIsASignedBodylessDeleteAnd404IsReported() async throws {
        let server = RouteStubURLProtocol.makeServer()
        server.on(Self.deleteRoute, RouteResponse(status: 204, body: Data()), .json(404, "{}"))
        let signer = RecordingSigner()

        try await server.client.deleteBackup(signer: signer)

        let request = try XCTUnwrap(server.requests(Self.deleteRoute).first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.id), "aWQ=")
        XCTAssertEqual(signer.calls.map(\.method), ["DELETE"])
        XCTAssertEqual(signer.calls.map(\.pathAndQuery), ["/v1/backups"])
        do {
            try await server.client.deleteBackup(signer: signer)
            XCTFail("a 404 must surface")
        } catch {
            guard case .http(status: 404, body: _) = error else {
                return XCTFail("expected 404, got \(error)")
            }
        }
    }
}
