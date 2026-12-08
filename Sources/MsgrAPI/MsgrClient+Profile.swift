import Foundation

/// MSGR-2.9-IOS: the private-profile routes (MSGR-2.2-SERVER), the avatar object-store transfers, and the
/// contact-discovery routes (MSGR-2.3-SERVER). Every `/v1` route here is device-auth. The object store's presigned
/// URLs are absolute and carry NO `Authorization` header — the signature is in the URL, and the device credential must
/// never reach a third-party host. Like every route, nothing here logs a body, a URL or a header.
public extension MsgrClient {
    // MARK: - Profiles

    /// `PUT /profile`: stores the sealed profile (204).
    func putProfile(_ request: ProfileWriteRequest) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(.put, ["profile"], auth: .device, body: request)
    }

    /// `GET /profile/{aci}`: the peer's sealed profile, or nil when the account has none (404).
    func fetchProfile(aci: String) async throws(MsgrAPIError) -> ProfileResponse? {
        do throws(MsgrAPIError) {
            let profile: ProfileResponse = try await send(.get, ["profile", aci.lowercased()], auth: .device)
            return profile
        } catch .http(status: 404, body: _) {
            return nil
        }
    }

    /// `POST /profile/avatar/upload-url {contentLength}`: an object key and a presigned PUT for the sealed avatar.
    func avatarUploadURL(contentLength: Int) async throws(MsgrAPIError) -> AvatarUploadURLResponse {
        try await send(
            .post,
            ["profile", "avatar", "upload-url"],
            auth: .device,
            body: AvatarUploadURLRequest(contentLength: contentLength)
        )
    }

    /// PUTs the sealed avatar to the presigned `url` with exactly `headers` (the upload-url answer's), and no
    /// `Authorization` header. Only an https URL is accepted; anything else is `.transport(.unsupportedURL)`.
    func uploadAvatar(to url: URL, headers: [String: String], body: Data) async throws(MsgrAPIError) {
        var request = try Self.objectStoreRequest(url)
        request.httpMethod = "PUT"
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        _ = try await performRaw(request)
    }

    /// GETs a sealed avatar from the presigned `url`, with no `Authorization` header.
    func downloadAvatar(from url: URL) async throws(MsgrAPIError) -> Data {
        var request = try Self.objectStoreRequest(url)
        request.httpMethod = "GET"
        return try await performRaw(request).0
    }

    /// GETs an object from the presigned `url` (no `Authorization` header), holding at most `maxBytes`: a larger body
    /// is refused as `.transport(.dataLengthExceedsMaximum)` before or while it streams (MSGR-6.16-IOS, the group
    /// photo, whose blob any group editor or the relay picks).
    func downloadAvatar(from url: URL, maxBytes: Int) async throws(MsgrAPIError) -> Data {
        var request = try Self.objectStoreRequest(url)
        request.httpMethod = "GET"
        return try await performRaw(request, maxBytes: maxBytes)
    }

    // MARK: - Discovery

    /// `PUT /accounts/discoverability {byNumber}` (204).
    func setDiscoverability(byNumber: Bool) async throws(MsgrAPIError) {
        let _: EmptyBody = try await send(
            .put,
            ["accounts", "discoverability"],
            auth: .device,
            body: DiscoverabilityRequest(byNumber: byNumber)
        )
    }

    /// `GET /discovery/pepper`: the base64 HMAC key number hashes are computed with.
    func discoveryPepper() async throws(MsgrAPIError) -> DiscoveryPepperResponse {
        try await send(.get, ["discovery", "pepper"], auth: .device)
    }

    /// `POST /discovery/numbers {hashes}`: which of 1 … 1,000 hashes match a discoverable account. A 429 is
    /// `.rateLimited(retryAfter:)`.
    func discoverNumbers(hashes: [String]) async throws(MsgrAPIError) -> DiscoveryNumbersResponse {
        try await send(.post, ["discovery", "numbers"], auth: .device, body: DiscoveryNumbersRequest(hashes: hashes))
    }

    /// A bare request for a presigned object-store URL: https only, no `Authorization`, no JSON headers.
    private static func objectStoreRequest(_ url: URL) throws(MsgrAPIError) -> URLRequest {
        guard url.scheme?.lowercased() == "https" else { throw .transport(URLError(.unsupportedURL)) }
        return URLRequest(url: url)
    }
}
