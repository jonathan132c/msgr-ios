import Foundation
import MsgrAPI
import MsgrStorage

/// Resolves encrypted local media or downloads relay ciphertext. The authenticated attachment API client is
/// deliberately separate from the unauthenticated backup client. No plaintext temporary file is created.
public struct BackupPaidMediaSource: Sendable {
    private let attachments: EncryptedAttachmentStore
    private let attachmentClient: MsgrClient?
    private let transport: any AttachmentObjectTransport

    public init(
        attachments: EncryptedAttachmentStore,
        attachmentClient: MsgrClient?,
        transport: any AttachmentObjectTransport
    ) {
        self.attachments = attachments
        self.attachmentClient = attachmentClient
        self.transport = transport
    }

    /// Missing or corrupt local files fail; relay-only files verify the transport digest before any decryption.
    public func seal(
        _ row: BackupMediaRow, mediaKey: Data, nonce: Data, to destination: URL
    ) async throws(BackupPaidMediaFailure) -> BackupMediaCompletion {
        if let local = row.localFile {
            guard let source = attachments.url(for: local.fileID) else { throw .sourceUnavailable }
            return try BackupPaidMedia.reencrypt(
                BackupMediaSourceFile(url: source, key: local.key, nonce: local.nonce, expectedSize: row.size),
                mediaKey: mediaKey, nonce: nonce, to: destination
            )
        }
        guard let id = row.attachmentID, let key = row.transportKey, let baseNonce = row.transportNonce,
              let attachmentClient else { throw .sourceUnavailable }
        let downloaded: URL
        do {
            let url = try await attachmentClient.attachmentDownloadURL(attachmentId: id)
            downloaded = try await transport.get(from: url)
        } catch { throw .downloadFailed }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        let downloadedDigest: Data
        do {
            downloadedDigest = try AttachmentCipher.digest(ofFileAt: downloaded)
        } catch {
            throw .sourceUnavailable
        }
        guard downloadedDigest == row.transportDigest else { throw .digestMismatch }
        return try BackupPaidMedia.reencrypt(
            BackupMediaSourceFile(url: downloaded, key: key, nonce: baseNonce, expectedSize: row.size),
            mediaKey: mediaKey, nonce: nonce, to: destination
        )
    }
}
