import Foundation
@testable import MsgrAPI
import XCTest

/// The attachment routes (MSGR-5.1-SERVER's contract): device auth, the exact `{contentLength}` body, the presigned
/// URL validated (https only), the peer-supplied id validated (UUID only) before any request, 429 → `.rateLimited`;
/// and the object transport's PUT carries the signed headers but never the device credential.
final class MsgrClientAttachmentTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private let id = "0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35"

    func testUploadURLPostsTheCiphertextLengthWithDeviceAuth() async throws {
        let body = #"{"attachmentId":"\#(id.uppercased())","uploadUrl":"https://objects.test/a/\#(id)?X-Amz-Signature=s","#
            + #""uploadHeaders":{"content-length":"1040"}}"#
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(body.utf8)),
            credential: credential
        )

        let target = try await client.requestAttachmentUpload(contentLength: 1040)

        XCTAssertEqual(target.attachmentId, id, "the id is normalized to lowercase")
        XCTAssertEqual(target.url.absoluteString, "https://objects.test/a/\(id)?X-Amz-Signature=s")
        XCTAssertEqual(target.headers, ["content-length": "1040"])
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path(), "/v1/attachments/upload-url")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
        XCTAssertEqual(try String(data: XCTUnwrap(request.httpBody), encoding: .utf8), #"{"contentLength":1040}"#)
    }

    func testAnUploadURLThatIsNotHTTPSIsRefused() async {
        for url in ["http://objects.test/a", "objects.test/a", "file:///etc/passwd"] {
            let body = #"{"attachmentId":"\#(id)","uploadUrl":"\#(url)","uploadHeaders":{}}"#
            let (client, _) = StubURLProtocol.makeClient(
                responding: StubResponse(status: 200, body: Data(body.utf8)),
                credential: credential
            )
            await XCTAssertThrowsErrorAsync(try await client.requestAttachmentUpload(contentLength: 1)) {
                XCTAssertEqual($0 as? MsgrAPIError, .insecureObjectURL, url)
            }
        }
    }

    func testAMintedIdThatIsNotAUUIDIsRefused() async {
        let body = #"{"attachmentId":"../keys","uploadUrl":"https://objects.test/a","uploadHeaders":{}}"#
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(body.utf8)),
            credential: credential
        )
        await XCTAssertThrowsErrorAsync(try await client.requestAttachmentUpload(contentLength: 1)) {
            XCTAssertEqual($0 as? MsgrAPIError, .invalidAttachmentID)
        }
    }

    func testRateLimitedUploadURLCarriesRetryAfter() async {
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 429, body: Data(#"{"retryAfter":60}"#.utf8)),
            credential: credential
        )
        await XCTAssertThrowsErrorAsync(try await client.requestAttachmentUpload(contentLength: 1)) {
            XCTAssertEqual($0 as? MsgrAPIError, .rateLimited(retryAfter: 60))
        }
    }

    func testDownloadURLGetsThePresignedURL() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(
                status: 200,
                body: Data(#"{"downloadUrl":"https://objects.test/a/\#(id)?X-Amz-Signature=d"}"#.utf8)
            ),
            credential: credential
        )

        let url = try await client.attachmentDownloadURL(attachmentId: id.uppercased())

        XCTAssertEqual(url.host(), "objects.test")
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path(), "/v1/attachments/\(id)/download-url")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testAPeerSuppliedIdThatIsNotAUUIDIsRefusedBeforeAnyRequest() async {
        let (client, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200), credential: credential)
        for bad in ["../../accounts/push", "", "x/download-url", "0f8e2a64"] {
            await XCTAssertThrowsErrorAsync(try await client.attachmentDownloadURL(attachmentId: bad)) {
                XCTAssertEqual($0 as? MsgrAPIError, .invalidAttachmentID, bad)
            }
        }
        XCTAssertEqual(StubURLProtocol.requests(host: host).count, 0)
    }

    func testThePresignedPutCarriesTheSignedHeadersButNeverTheCredential() async throws {
        let (_, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 200), credential: credential)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let transport = URLSessionAttachmentTransport(session: URLSession(configuration: configuration))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let url = try XCTUnwrap(URL(string: "https://\(host)/objects/\(id)?X-Amz-Signature=s"))

        try await transport.put(
            fileAt: file,
            to: url,
            headers: ["content-length": "3", "Authorization": "Basic smuggled"]
        )

        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.httpBody, Data([1, 2, 3]))
    }

    func testANon2xxObjectStoreAnswerIsAnHTTPError() async throws {
        let (_, host) = StubURLProtocol.makeClient(responding: StubResponse(status: 403), credential: credential)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let transport = URLSessionAttachmentTransport(session: URLSession(configuration: configuration))
        let url = try XCTUnwrap(URL(string: "https://\(host)/objects/\(id)"))
        await XCTAssertThrowsErrorAsync(try await transport.get(from: url)) {
            guard case .http(status: 403, body: _) = $0 as? MsgrAPIError else {
                return XCTFail("unexpected \($0)")
            }
        }
    }
}

/// `XCTAssertThrowsError` for an async expression.
func XCTAssertThrowsErrorAsync(
    _ expression: @autoclosure () async throws -> some Any,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ handler: (any Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("no error was thrown", file: file, line: line)
    } catch {
        handler(error)
    }
}
