import Foundation

/// The secure-backup lifecycle routes (MSGR-9.7-IOS over MSGR-1.12-SERVER, docs/secure-backups.md "Scheduling and
/// turning off").
///
/// Both are built on `signedBackupRequest`: no `Authorization` header (a backup belongs to the recovery key, not the
/// account), the `X-Backup-*` signature over the exact method and path with an empty body. Nothing here logs.
public extension MsgrClient {
    /// `GET /backups/info` (signed): the backup's tier, sizes and the server-verified time of its last archive. A bad
    /// signature or stale timestamp is `.unauthorized`, a backup the server no longer has `.http(status: 404, …)`.
    func backupInfo(signer: some BackupRequestSigning) async throws(MsgrAPIError) -> BackupInfoResponse {
        let request = try signedBackupRequest(.get, ["backups", "info"], signer: signer)
        return try await perform(request)
    }

    /// `DELETE /backups` (signed, no body): deletes the backup's record, archive and media at once and for good (204).
    /// A backup the server no longer has answers `.http(status: 404, …)` — the caller decides whether that is settled.
    func deleteBackup(signer: some BackupRequestSigning) async throws(MsgrAPIError) {
        let request = try signedBackupRequest(.delete, ["backups"], signer: signer)
        let _: EmptyBody = try await perform(request)
    }
}
