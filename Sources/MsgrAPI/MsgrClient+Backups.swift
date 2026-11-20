import Foundation

/// The secure-backup routes (MSGR-9.3-IOS over MSGR-9.1-SERVER, docs/secure-backups.md).
///
/// A backup belongs to a recovery key, not an account: the server serves these routes OUTSIDE device auth, so no
/// backup request ever carries the device's `Authorization` header (which would tie the backupId to the aci). `PUT
/// /backups/auth` is unsigned; every later backup route is built by `signedBackupRequest`, which attaches the
/// `BackupRequestSigning` headers over the exact path, query and body that go on the wire. Like every route here they
/// never log: the backupId, the public key and the signature are headers or body bytes only.
public extension MsgrClient {
    /// Activates the requested provider through the server stub. The response, rather than the intent, is authority.
    func setBackupTier(
        _ tier: BackupServiceTier,
        receipt: String? = nil,
        signer: some BackupRequestSigning
    ) async throws(MsgrAPIError) -> BackupServiceTier {
        let body: Data
        do {
            body = try MsgrWire.makeEncoder().encode(SetBackupTierRequest(tier: tier, receipt: receipt))
        } catch {
            preconditionFailure("MsgrAPI request body failed to encode")
        }
        let request = try signedBackupRequest(.put, ["backups", "tier"], body: body, signer: signer)
        let response: BackupTierResponse = try await perform(request)
        return response.tier
    }

    /// Requests a paid media PUT target. All signed object headers are preserved except device Authorization.
    func requestBackupMediaUpload(
        mediaId: String,
        contentLength: Int64,
        signer: some BackupRequestSigning
    ) async throws(MsgrAPIError) -> BackupUploadTarget {
        guard UUID(uuidString: mediaId) != nil else { throw .invalidAttachmentID }
        let body: Data
        do {
            body = try MsgrWire.makeEncoder().encode(
                BackupMediaUploadURLRequest(mediaId: mediaId, contentLength: contentLength)
            )
        } catch {
            preconditionFailure("MsgrAPI request body failed to encode")
        }
        let request = try signedBackupRequest(.post, ["backups", "media", "upload-url"], body: body, signer: signer)
        let response: BackupUploadURLResponse = try await perform(request)
        let lengths = response.uploadHeaders.filter { $0.key.lowercased() == "content-length" }
        guard lengths.count == 1, let length = lengths.first?.value,
              Int64(length) == contentLength else { throw .undecodableResponse(status: 200) }
        return try BackupUploadTarget(
            url: Self.objectURL(response.uploadUrl),
            headers: response.uploadHeaders.filter { $0.key.lowercased() != "authorization" }
        )
    }

    /// `PUT /backups/auth` `{publicKey}` with `X-Backup-Id`: registers the auth public key (204). Idempotent for the
    /// same key; a backupId already registered under ANOTHER key answers 409 (`.http(status: 409, …)`).
    func registerBackupAuth(backupId: Data, publicKey: Data) async throws(MsgrAPIError) {
        let body: Data
        do {
            body = try MsgrWire.makeEncoder().encode(SetBackupAuthRequest(publicKey: publicKey))
        } catch {
            preconditionFailure("MsgrAPI request body failed to encode")
        }
        var request = try makeRequest(.put, ["backups", "auth"], auth: .none, body: body)
        request.setValue(backupId.base64EncodedString(), forHTTPHeaderField: BackupHeader.id)
        let _: EmptyBody = try await perform(request)
    }
}

extension MsgrClient {
    /// One signed backup request: no `Authorization` header, then the signer's three headers over the method, the
    /// URL's percent-encoded path and query exactly as sent, and `body` (empty when nil). A signer that throws (no
    /// stored backup key) is `.missingCredential` and nothing is sent. MSGR-9.4-IOS's archive routes are built on it.
    func signedBackupRequest(
        _ method: Method,
        _ path: [String],
        query: [URLQueryItem] = [],
        body: Data? = nil,
        signer: some BackupRequestSigning
    ) throws(MsgrAPIError) -> URLRequest {
        var request = try makeRequest(method, path, auth: .none, body: body)
        if !query.isEmpty, let url = request.url {
            request.url = url.appending(queryItems: query)
        }
        guard let url = request.url else { throw .transport(URLError(.badURL)) }
        let headers: [String: String]
        do {
            headers = try signer.signedHeaders(
                method: method.rawValue,
                pathAndQuery: Self.pathAndQuery(of: url),
                body: body ?? Data()
            )
        } catch {
            throw .missingCredential
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// The request target as the server's `request.raw.url` sees it: the percent-encoded path, then `?query` when
    /// there is one.
    static func pathAndQuery(of url: URL) -> String {
        let path = url.path(percentEncoded: true)
        guard let query = url.query(percentEncoded: true), !query.isEmpty else { return path }
        return path + "?" + query
    }
}
