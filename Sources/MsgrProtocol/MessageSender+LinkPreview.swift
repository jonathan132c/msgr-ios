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

    /// The card for `preview` on a text of `body` that never leaves this device (MSGR-4.23-IOS, Note to Self): the
    /// thumbnail is stripped and kept only as the sender's re-sealed local copy — no upload-url request, no
    /// object-store PUT, nothing to wait for. Its row has no remote id and an empty digest (there is no transport
    /// ciphertext); a thumbnail that cannot be stripped or kept is left out. Only `row` is meaningful; nothing sends
    /// `document`.
    func localLinkPreview(_ preview: OutgoingLinkPreview?, body: String) -> PreparedLinkPreview? {
        guard let preview, LinkPreviewRules.previewURLMatchesBody(url: preview.url, body: body) else { return nil }
        let title = LinkPreviewRules.boundedTitle(preview.title)
        let description = LinkPreviewRules.boundedDescription(preview.description)
        var thumbnail: NewAttachment?
        if let stripped = Self.strippedThumbnail(preview.image), let local = keepLocalCopy(of: .data(stripped.data)) {
            thumbnail = NewAttachment(
                remoteID: nil,
                contentType: "image/jpeg",
                size: Int64(stripped.data.count),
                width: stripped.width,
                height: stripped.height,
                digest: Data(),
                localFile: local,
                state: .stored
            )
        }
        return PreparedLinkPreview(
            document: ContentDocument.LinkPreview(url: preview.url, title: title, description: description, image: nil),
            row: NewLinkPreview(url: preview.url, title: title, description: description, thumbnail: thumbnail)
        )
    }

    /// Inserts the outgoing text and its card in one transaction, pending unless `status` says otherwise; a refused
    /// insert deletes the card's local thumbnail copy (nothing names it).
    func insertOutgoingText(
        conversationID: String,
        body: String,
        quote: QuoteReference?,
        timestamp: Int64,
        card: PreparedLinkPreview?,
        status: MessageStatus? = nil,
        messageID: String? = nil
    ) throws(MessageSendFailure) -> OutgoingInsert {
        do {
            return try storage {
                try messages.insertOutgoingText(
                    conversationID: conversationID,
                    body: body,
                    quote: quote,
                    timestamp: timestamp,
                    linkPreview: card?.row,
                    status: status,
                    messageID: messageID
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
        guard let stripped = Self.strippedThumbnail(image) else { return nil }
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

    /// `image` as a thumbnail: a raster image within the size cap, re-encoded without metadata and downscaled; nil
    /// otherwise.
    private static func strippedThumbnail(_ image: Data?) -> StrippedImage? {
        guard let image, image.count <= LinkPreviewRules.maxImageBytes, ImageMetadataStripper.isImage(image) else {
            return nil
        }
        return try? ImageMetadataStripper.strip(image, maxPixel: LinkPreviewRules.maxThumbnailPixel)
    }
}
