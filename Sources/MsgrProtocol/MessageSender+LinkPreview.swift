import Foundation
import MsgrCore
import MsgrStorage

/// A link-preview card the sender attaches to a text (MSGR-5.13-IOS): what its own Generate preview fetch found. The
/// image bytes are the fetched raster thumbnail; they are re-encoded without metadata, sealed and uploaded like any
/// attachment before anything is sent.
public struct OutgoingLinkPreview: Equatable, Sendable {
    public let url: String
    public let title: String?
    public let description: String?
    public let image: Data?

    public init(url: String, title: String?, description: String?, image: Data?) {
        self.url = url
        self.title = title
        self.description = description
        self.image = image
    }
}

/// The send half of link previews (MSGR-5.13-IOS).
///
/// Invariants:
/// - A card whose url is not exactly one of the body's links (`LinkPreviewRules.previewURLMatchesBody`) is dropped:
///   the text is sent without it.
/// - Plain title and description are bounded here (`LinkPreviewRules`), whoever produced them; never HTML.
/// - The thumbnail takes the attachment path: `ImageMetadataStripper` (no metadata, downscaled), a fresh key and nonce
///   (`AttachmentCipher`), `POST /attachments/upload-url` for the exact ciphertext length and a PUT of only that
///   ciphertext without an Authorization header; its key, nonce and digest travel only inside the Signal-encrypted
///   document (`ContentDocument.LinkPreview.image`). The sender keeps its own copy re-sealed under a per-file key.
/// - A thumbnail that is not a raster image, cannot be stripped or cannot be uploaded is left out: the card is sent
///   without one — never the reason a message fails.
extension MessageSender {
    /// What `sendText` stores and sends for a card.
    struct PreparedLinkPreview {
        let document: ContentDocument.LinkPreview
        let row: NewLinkPreview
    }

    /// The card for `preview` on a text of `body`, with its thumbnail uploaded; nil when there is none to send.
    func preparedLinkPreview(_ preview: OutgoingLinkPreview?, body: String) async -> PreparedLinkPreview? {
        guard let preview, LinkPreviewRules.previewURLMatchesBody(url: preview.url, body: body) else { return nil }
        let title = LinkPreviewRules.boundedTitle(preview.title)
        let description = LinkPreviewRules.boundedDescription(preview.description)
        let thumbnail = await uploadedThumbnail(preview.image)
        return PreparedLinkPreview(
            document: ContentDocument.LinkPreview(
                url: preview.url,
                title: title,
                description: description,
                image: thumbnail?.file
            ),
            row: NewLinkPreview(
                url: preview.url,
                title: title,
                description: description,
                thumbnail: thumbnail.map { Self.row(for: $0.file, local: $0.local) }
            )
        )
    }

    /// Inserts the pending outgoing text and its card in one transaction; a refused insert deletes the card's local
    /// thumbnail copy (nothing names it).
    func insertOutgoingText(
        conversationID: String,
        body: String,
        quote: QuoteReference?,
        timestamp: Int64,
        card: PreparedLinkPreview?
    ) throws(MessageSendFailure) -> OutgoingInsert {
        do {
            return try storage {
                try messages.insertOutgoingText(
                    conversationID: conversationID,
                    body: body,
                    quote: quote,
                    timestamp: timestamp,
                    linkPreview: card?.row
                )
            }
        } catch {
            if let file = card?.row.thumbnail?.localFile {
                try? attachmentStore.delete(fileID: file.fileID)
            }
            throw error
        }
    }

    /// The stripped, sealed and uploaded thumbnail and the sender's own copy; nil when there is none or any step
    /// failed (the card is then sent without an image).
    private func uploadedThumbnail(
        _ image: Data?
    ) async -> (file: ContentDocument.Attachment, local: AttachmentLocalFile?)? {
        guard let image, image.count <= LinkPreviewRules.maxImageBytes, ImageMetadataStripper.isImage(image),
              let stripped = try? ImageMetadataStripper.strip(image, maxPixel: LinkPreviewRules.maxThumbnailPixel)
        else { return nil }
        let content = OutgoingAttachmentSource.Content.data(stripped.data)
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let outbox = attachmentStore.outbox.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
        defer { try? FileManager.default.removeItem(at: outbox) }
        guard let uploaded = try? await upload(content, through: outbox, key: key, nonce: nonce) else { return nil }
        let file = ContentDocument.Attachment(
            attachmentId: uploaded.target.attachmentId,
            contentType: "image/jpeg",
            digest: uploaded.sealed.digest,
            height: stripped.height,
            key: key,
            nonce: nonce,
            size: uploaded.sealed.plaintextSize,
            viewOnce: false,
            width: stripped.width
        )
        return (file, keepLocalCopy(of: content))
    }
}
