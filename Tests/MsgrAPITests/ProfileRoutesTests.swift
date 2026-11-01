import Foundation
import MsgrAPI
import XCTest

/// MSGR-2.9-IOS: the shapes of MSGR-2.2-SERVER's profile routes and MSGR-2.3-SERVER's discoverability route, and the
/// object-store transfers that must never carry the device credential.
final class ProfileRoutesTests: XCTestCase {
    private static let credential = DeviceCredential(aci: "A", deviceId: 1, password: "p")
    private static let aci = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private static func body(_ request: URLRequest?) -> String? {
        request?.httpBody.flatMap { String(data: $0, encoding: .utf8) }
    }

    func testPutProfileSendsOnlyTheCiphertextFieldsWithDeviceAuth() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("PUT /v1/profile", RouteResponse(status: 204, body: Data()))

        try await server.client.putProfile(ProfileWriteRequest(
            nameCiphertext: "bmFtZQ==",
            aboutCiphertext: "YQ==",
            avatarKey: nil
        ))
        try await server.client.putProfile(ProfileWriteRequest(
            nameCiphertext: "bg==",
            aboutCiphertext: "YQ==",
            avatarKey: "avatars/a/k"
        ))

        let requests = server.requests("PUT /v1/profile")
        XCTAssertEqual(Self.body(requests.first), #"{"aboutCiphertext":"YQ==","nameCiphertext":"bmFtZQ=="}"#)
        XCTAssertEqual(
            Self.body(requests.last),
            #"{"aboutCiphertext":"YQ==","avatarKey":"avatars\/a\/k","nameCiphertext":"bg=="}"#
        )
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Basic QS4xOnA=")
    }

    func testFetchProfileDecodesTheResponseAndMapsNotFoundToNil() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        let route = "GET /v1/profile/\(Self.aci)"
        server.on(
            route,
            .json(
                200,
                #"{"nameCiphertext":"bg==","aboutCiphertext":"YQ==","identityKey":"BQ==","updatedAt":"v1"}"#
            ),
            .json(404, #"{"error":{"code":"NOT_FOUND","message":"m","requestId":"r"}}"#)
        )

        let found = try await server.client.fetchProfile(aci: Self.aci.uppercased())
        XCTAssertEqual(found, ProfileResponse(
            nameCiphertext: "bg==",
            aboutCiphertext: "YQ==",
            identityKey: "BQ==",
            updatedAt: "v1",
            avatarUrl: nil
        ))
        let missing = try await server.client.fetchProfile(aci: Self.aci)
        XCTAssertNil(missing)
        XCTAssertEqual(server.requests(route).count, 2, "the aci is lowercased in the path")
    }

    /// MSGR-2.15-IOS: the MSGR-1.13-SERVER body as the server serves it — `updatedAt` an opaque 22-character base64url
    /// token (profiles.version), `avatarUrl` present only with an avatar. The token is carried verbatim, never parsed.
    func testTheProfileResponseCarriesTheServersOpaqueUpdatedAtToken() throws {
        let json = """
        {"nameCiphertext":"bg==","aboutCiphertext":"YQ==","identityKey":"BQ==",\
        "updatedAt":"Zk3x_-9QwErTyUiOpAsDfG","avatarUrl":"https://objects.example/avatars/k?X-Sig=1"}
        """
        let decoded = try MsgrWire.makeDecoder().decode(ProfileResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.updatedAt, "Zk3x_-9QwErTyUiOpAsDfG")
        XCTAssertEqual(decoded.avatarUrl, "https://objects.example/avatars/k?X-Sig=1")
    }

    /// Pre-fix the type had no `updatedAt` and decoded this body; now a body without the required token is refused,
    /// so a client can never silently treat every fetch as "unchanged" or "changed".
    func testAProfileResponseWithoutUpdatedAtDoesNotDecode() {
        let json = #"{"nameCiphertext":"bg==","aboutCiphertext":"YQ==","identityKey":"BQ=="}"#
        XCTAssertThrowsError(try MsgrWire.makeDecoder().decode(ProfileResponse.self, from: Data(json.utf8)))
        let null = #"{"nameCiphertext":"bg==","aboutCiphertext":"YQ==","identityKey":"BQ==","updatedAt":null}"#
        XCTAssertThrowsError(try MsgrWire.makeDecoder().decode(ProfileResponse.self, from: Data(null.utf8)))
    }

    func testAvatarUploadURLAndTheObjectStoreTransfersCarryNoAuthorization() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("POST /v1/profile/avatar/upload-url", .json(200, """
        {"avatarKey":"avatars/a/k","uploadUrl":"https://\(server.host)/obj/k","uploadHeaders":{"content-length":"3"}}
        """))
        server.on("PUT /obj/k", RouteResponse(status: 200, body: Data()))
        server.on("GET /obj/k", RouteResponse(status: 200, body: Data([1, 2, 3])))

        let upload = try await server.client.avatarUploadURL(contentLength: 3)
        XCTAssertEqual(Self.body(server.requests("POST /v1/profile/avatar/upload-url").first), #"{"contentLength":3}"#)
        let url = try XCTUnwrap(URL(string: upload.uploadUrl))
        try await server.client.uploadAvatar(to: url, headers: upload.uploadHeaders, body: Data([1, 2, 3]))
        let downloaded = try await server.client.downloadAvatar(from: url)

        XCTAssertEqual(downloaded, Data([1, 2, 3]))
        for request in server.requests("PUT /obj/k") + server.requests("GET /obj/k") {
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "the credential reached the object store")
        }
        XCTAssertEqual(server.requests("PUT /obj/k").first?.value(forHTTPHeaderField: "content-length"), "3")
    }

    func testAnObjectStoreURLThatIsNotHTTPSIsRefusedBeforeAnyRequest() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        let url = try XCTUnwrap(URL(string: "http://\(server.host)/obj/k"))
        do {
            try await server.client.uploadAvatar(to: url, headers: [:], body: Data())
            XCTFail("an http object-store URL was used")
        } catch {
            XCTAssertEqual(error, .transport(URLError(.unsupportedURL)))
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testDiscoverabilityCarriesExactlyByNumber() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("PUT /v1/accounts/discoverability", RouteResponse(status: 204, body: Data()))

        try await server.client.setDiscoverability(byNumber: false)

        XCTAssertEqual(Self.body(server.requests("PUT /v1/accounts/discoverability").first), #"{"byNumber":false}"#)
    }

    func testDiscoveryRateLimitsMapToRetryAfter() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: Self.credential)
        server.on("POST /v1/discovery/numbers", .json(429, #"{"retryAfter":12}"#))
        do {
            _ = try await server.client.discoverNumbers(hashes: ["h"])
            XCTFail("a 429 decoded")
        } catch {
            XCTAssertEqual(error, .rateLimited(retryAfter: 12))
        }
    }
}
