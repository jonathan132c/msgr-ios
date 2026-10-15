import Foundation

// The attachment routes' bodies (MSGR-5.1-SERVER, src/attachments/routes.ts). The relay mints presigned object-store
// URLs and records only (id, size, created_at, uploader); it never sees an attachment key or a plaintext byte.

/// `POST /attachments/upload-url` request. `contentLength` is the EXACT ciphertext size (1 ... 100 MiB): the server
/// presigns the PUT for that content-length, so the object store refuses any other body size.
public struct AttachmentUploadURLRequest: Codable, Equatable, Sendable {
    public let contentLength: Int64

    public init(contentLength: Int64) {
        self.contentLength = contentLength
    }
}

/// `POST /attachments/upload-url` response: the server-minted id, the presigned PUT URL (valid 1 hour) and the headers
/// the PUT must carry unchanged (`content-length` is inside the signature).
public struct AttachmentUploadURLResponse: Codable, Equatable, Sendable {
    public let attachmentId: String
    public let uploadUrl: String
    public let uploadHeaders: [String: String]

    public init(attachmentId: String, uploadUrl: String, uploadHeaders: [String: String]) {
        self.attachmentId = attachmentId
        self.uploadUrl = uploadUrl
        self.uploadHeaders = uploadHeaders
    }
}

/// `GET /attachments/{attachmentId}/download-url` response: a presigned GET URL, valid 10 minutes.
public struct AttachmentDownloadURLResponse: Codable, Equatable, Sendable {
    public let downloadUrl: String

    public init(downloadUrl: String) {
        self.downloadUrl = downloadUrl
    }
}

/// Where one attachment's ciphertext goes, validated: the id is a UUID (lowercased) and the URL is https.
public struct AttachmentUploadTarget: Equatable, Sendable {
    public let attachmentId: String
    public let url: URL
    /// Sent unchanged on the PUT (the server signed them); never an Authorization header.
    public let headers: [String: String]

    public init(attachmentId: String, url: URL, headers: [String: String]) {
        self.attachmentId = attachmentId
        self.url = url
        self.headers = headers
    }
}

public extension MsgrClient {
    /// `POST /attachments/upload-url` (device auth) for `contentLength` ciphertext bytes. A returned URL that is not
    /// https, or an id that is not a UUID, throws `.insecureObjectURL` / `.invalidAttachmentID` instead of being used.
    /// 429 (100 uploads an hour, 1 GiB a day) is `.rateLimited(retryAfter:)`.
    func requestAttachmentUpload(contentLength: Int64) async throws(MsgrAPIError) -> AttachmentUploadTarget {
        let response: AttachmentUploadURLResponse = try await sendJSON(
            .post,
            ["attachments", "upload-url"],
            body: AttachmentUploadURLRequest(contentLength: contentLength)
        )
        guard let id = Self.attachmentID(response.attachmentId) else { throw .invalidAttachmentID }
        let headers = response.uploadHeaders.filter { $0.key.lowercased() != "authorization" }
        return try AttachmentUploadTarget(attachmentId: id, url: Self.objectURL(response.uploadUrl), headers: headers)
    }

    /// `GET /attachments/{attachmentId}/download-url` (device auth). The id comes from a PEER's message, so one that is
    /// not a UUID throws `.invalidAttachmentID` before any request is built; a returned URL that is not https throws
    /// `.insecureObjectURL`. 404 (unknown or past the 45-day expiry) arrives as `.http(status: 404, …)`.
    func attachmentDownloadURL(attachmentId: String) async throws(MsgrAPIError) -> URL {
        guard let id = Self.attachmentID(attachmentId) else { throw .invalidAttachmentID }
        let response: AttachmentDownloadURLResponse = try await getJSON(["attachments", id, "download-url"])
        return try Self.objectURL(response.downloadUrl)
    }

    /// `raw` as a lowercased UUID string, or nil.
    static func attachmentID(_ raw: String) -> String? {
        UUID(uuidString: raw).map { $0.uuidString.lowercased() }
    }

    /// `raw` as an absolute https URL with a host, else `.insecureObjectURL`.
    static func objectURL(_ raw: String) throws(MsgrAPIError) -> URL {
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host() != nil else {
            throw .insecureObjectURL
        }
        return url
    }
}
