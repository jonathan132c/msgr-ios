import Foundation

// The secure-backup restore reads of MSGR-1.12-SERVER's contract (MSGR-9.6-IOS; src/backups/routes.ts
// `GET /v1/backups/media/:mediaId/download-url`, `msgr-server-backups-media-download-url-response-v1`). Field names
// are the wire names verbatim.

/// `GET /backups/media/{mediaId}/download-url` response: a presigned GET of one paid media object. Required and never
/// null; a bearer credential for the object until it expires, so it is never logged or stored.
public struct BackupMediaDownloadURLResponse: Codable, Equatable, Sendable {
    public let downloadUrl: String

    public init(downloadUrl: String) {
        self.downloadUrl = downloadUrl
    }
}

/// The restore's reads (MSGR-9.6-IOS). Like every backup route they are built on `signedBackupRequest`: no
/// `Authorization` header (a backup belongs to the recovery key, not an account — and a fresh install restores before
/// it has a device credential), the `X-Backup-*` signature over the exact method, path and an empty body. The object
/// GETs themselves go to the presigned URLs these return, through the attachment object transport; the archive's is
/// signed too (`signedBackupGet`). Nothing here logs.
public extension MsgrClient {
    /// `GET /backups/media/{mediaId}/download-url` (signed). An id that is not a UUID is `.invalidAttachmentID` before
    /// any request; a URL that is not https is `.insecureObjectURL`; an object the backup does not hold is
    /// `.http(status: 404, …)`.
    func backupMediaDownloadURL(mediaId: String, signer: some BackupRequestSigning) async throws(MsgrAPIError) -> URL {
        guard let id = Self.attachmentID(mediaId) else { throw .invalidAttachmentID }
        let request = try signedBackupRequest(.get, ["backups", "media", id, "download-url"], signer: signer)
        let response: BackupMediaDownloadURLResponse = try await perform(request)
        return try Self.objectURL(response.downloadUrl)
    }
}

public extension AttachmentObjectTransport {
    /// GETs a backup's presigned archive URL carrying the `X-Backup-*` signature over `GET`, the URL's exact
    /// percent-encoded path and query and an empty body — the canonical form of every backup route, so the download is
    /// signed with the derived auth key like `GET /backups/info`. A signer that cannot sign is `.missingCredential`,
    /// before any request.
    func signedBackupGet(from url: URL, signer: some BackupRequestSigning) async throws(MsgrAPIError) -> URL {
        let headers: [String: String]
        do {
            headers = try signer.signedHeaders(
                method: "GET", pathAndQuery: MsgrClient.pathAndQuery(of: url), body: Data()
            )
        } catch {
            throw .missingCredential
        }
        return try await get(from: url, headers: headers)
    }
}

public extension BackupInfoResponse {
    /// The archive's presigned GET, validated: nil before the first archive was uploaded (the server omits the key);
    /// `.insecureObjectURL` for anything that is not an absolute https URL.
    func archiveDownloadURL() throws(MsgrAPIError) -> URL? {
        guard let archiveDownloadUrl else { return nil }
        return try MsgrClient.objectURL(archiveDownloadUrl)
    }
}
