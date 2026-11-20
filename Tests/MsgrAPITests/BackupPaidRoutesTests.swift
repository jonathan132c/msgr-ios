import Foundation
@testable import MsgrAPI
import XCTest

final class BackupPaidRoutesTests: XCTestCase {
    private struct Signer: BackupRequestSigning {
        func signedHeaders(method _: String, pathAndQuery _: String, body _: Data) throws -> [String: String] {
            [BackupHeader.id: "aWQ=", BackupHeader.timestamp: "1", BackupHeader.signature: "c2ln"]
        }
    }

    func testTierRequestOmitsAbsentReceiptAndUsesGrantedTier() async throws {
        let server = RouteStubURLProtocol.makeServer(
            credential: DeviceCredential(aci: UUID().uuidString, deviceId: 1, password: "device-secret")
        )
        server.on("PUT /v1/backups/tier", .json(200, #"{"tier":"free"}"#))
        let granted = try await server.client.setBackupTier(.paid, signer: Signer())
        XCTAssertEqual(granted, .free)
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(try String(data: XCTUnwrap(request.httpBody), encoding: .utf8), #"{"tier":"paid"}"#)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: BackupHeader.signature), "c2ln")
        let withReceipt = try MsgrWire.makeEncoder().encode(SetBackupTierRequest(tier: .paid, receipt: "stub-receipt"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: withReceipt) as? [String: String])
        XCTAssertEqual(json, ["tier": "paid", "receipt": "stub-receipt"])
    }

    func testRequiredTierAndTargetFieldsRejectAbsentNullAndUnknownValues() async throws {
        for body in [#"{}"#, #"{"tier":null}"#, #"{"tier":"trial"}"#, #"{"tier":1}"#] {
            let server = RouteStubURLProtocol.makeServer()
            server.on("PUT /v1/backups/tier", .json(200, body))
            do {
                _ = try await server.client.setBackupTier(.paid, signer: Signer())
                XCTFail("malformed tier response accepted")
            } catch { /* The production decoder must refuse it. */ }
        }
        for body in [
            #"{}"#,
            #"{"uploadUrl":null,"uploadHeaders":{}}"#,
            #"{"uploadUrl":"https://o.test/a","uploadHeaders":null}"#,
        ] {
            let server = RouteStubURLProtocol.makeServer()
            server.on("POST /v1/backups/media/upload-url", .json(200, body))
            do {
                _ = try await server.client.requestBackupMediaUpload(
                    mediaId: UUID().uuidString.lowercased(), contentLength: 28, signer: Signer()
                )
                XCTFail("malformed media response accepted")
            } catch { /* Required fields are nonoptional and nonnull. */ }
        }
    }

    func testMediaUploadUsesExactWireNamesAndPreservesSignedHeaders() async throws {
        let server = RouteStubURLProtocol.makeServer()
        let id = "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c"
        server.on("POST /v1/backups/media/upload-url", .json(
            200,
            #"{"uploadUrl":"https://o.test/a?sig=1","uploadHeaders":{"content-length":"28","x-proof":"yes"}}"#
        ))
        let target = try await server.client.requestBackupMediaUpload(mediaId: id, contentLength: 28, signer: Signer())
        XCTAssertEqual(target.headers, ["content-length": "28", "x-proof": "yes"])
        let request = try XCTUnwrap(server.requests.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["mediaId", "contentLength"])
        XCTAssertEqual(json["mediaId"] as? String, id)
        XCTAssertEqual(json["contentLength"] as? Int, 28)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let insecure = RouteStubURLProtocol.makeServer()
        insecure.on("POST /v1/backups/media/upload-url", .json(
            200,
            #"{"uploadUrl":"http://o.test/a","uploadHeaders":{"content-length":"28"}}"#
        ))
        do {
            _ = try await insecure.client.requestBackupMediaUpload(mediaId: id, contentLength: 28, signer: Signer())
            XCTFail("insecure target accepted")
        } catch { XCTAssertEqual(error, .insecureObjectURL) }
    }

    func testMediaUploadTargetRequiresTheExactSignedLength() async throws {
        for headers in [
            #"{}"#,
            #"{"content-length":"27"}"#,
            #"{"content-length":"wrong"}"#,
            #"{"content-length":"28","Content-Length":"29"}"#,
        ] {
            let server = RouteStubURLProtocol.makeServer()
            server.on("POST /v1/backups/media/upload-url", .json(
                200,
                "{\"uploadUrl\":\"https://o.test/a\",\"uploadHeaders\":\(headers)}"
            ))
            do {
                _ = try await server.client.requestBackupMediaUpload(
                    mediaId: UUID().uuidString.lowercased(), contentLength: 28, signer: Signer()
                )
                XCTFail("target with missing, ambiguous or mismatched signed length accepted")
            } catch { XCTAssertEqual(error, .undecodableResponse(status: 200)) }
        }
        let server = RouteStubURLProtocol.makeServer()
        server.on("POST /v1/backups/media/upload-url", .json(
            200,
            #"{"uploadUrl":"https://o.test/a","uploadHeaders":{"Content-Length":"28"}}"#
        ))
        let target = try await server.client.requestBackupMediaUpload(
            mediaId: UUID().uuidString.lowercased(), contentLength: 28, signer: Signer()
        )
        XCTAssertEqual(target.headers, ["Content-Length": "28"])
    }
}
