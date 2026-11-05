import Foundation

/// The secure-backup archive upload route (MSGR-9.4-IOS over MSGR-9.1-SERVER, docs/secure-backups.md).
///
/// Built on `signedBackupRequest`: no `Authorization` header (a backup belongs to the recovery key, not the account),
/// and the `X-Backup-*` signature covers the exact path and JSON body sent. Nothing here logs; the presigned URL is a
/// bearer credential for the archive object until it expires.
public extension MsgrClient {
    /// `POST /backups/upload-url {contentLength}` (signed). Returns the presigned PUT target; a URL that is not https
    /// is `.insecureObjectURL`. 413 (over the backup's tier cap) arrives as `.http(status: 413, …)`, a bad signature or
    /// stale timestamp as `.unauthorized`, a backup the server no longer has as `.http(status: 404, …)`.
    func requestBackupUpload(
        contentLength: Int64,
        signer: some BackupRequestSigning
    ) async throws(MsgrAPIError) -> BackupUploadTarget {
        let body: Data
        do {
            body = try MsgrWire.makeEncoder().encode(BackupUploadURLRequest(contentLength: contentLength))
        } catch {
            preconditionFailure("MsgrAPI request body failed to encode")
        }
        let request = try signedBackupRequest(.post, ["backups", "upload-url"], body: body, signer: signer)
        let response: BackupUploadURLResponse = try await perform(request)
        let headers = response.uploadHeaders.filter { $0.key.lowercased() != "authorization" }
        return try BackupUploadTarget(url: Self.objectURL(response.uploadUrl), headers: headers)
    }
}
