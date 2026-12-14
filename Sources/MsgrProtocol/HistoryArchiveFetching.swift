import Foundation
import MsgrAPI

/// The archive could not be fetched: no network, a 404, a 5xx, an invalid id, an expired presigned URL. Payload-free.
public struct HistoryFetchFailure: Error, Equatable, Sendable {
    public init() {}
}

/// Downloads one archive part's CIPHERTEXT (MSGR-32.14-IOS): the importer verifies its digest and decrypts it itself,
/// so a fetcher never sees a key and never returns plaintext. The caller owns — and deletes — the returned file.
public protocol HistoryArchiveFetching: Sendable {
    /// The ciphertext of the relay attachment `attachmentId`, in a new temporary file.
    func download(attachmentId: String) async throws(HistoryFetchFailure) -> URL
}

/// The live fetcher: `GET /attachments/{id}/download-url`, then the presigned object GET — the relay hands out
/// ciphertext only.
public struct LiveHistoryArchiveFetcher: HistoryArchiveFetching {
    private let client: MsgrClient
    private let transport: any AttachmentObjectTransport

    public init(client: MsgrClient, transport: any AttachmentObjectTransport) {
        self.client = client
        self.transport = transport
    }

    public func download(attachmentId: String) async throws(HistoryFetchFailure) -> URL {
        do {
            let url = try await client.attachmentDownloadURL(attachmentId: attachmentId)
            return try await transport.get(from: url)
        } catch {
            throw HistoryFetchFailure()
        }
    }
}
