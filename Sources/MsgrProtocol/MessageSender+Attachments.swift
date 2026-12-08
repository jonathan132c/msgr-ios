import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// One file the user picked to send (MSGR-5.5-IOS): its bytes in memory (a photo, a recording) or on disk (a document),
/// with what the content document says about it.
public struct OutgoingAttachmentSource: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case data(Data)
        case file(URL)
    }

    public let content: Content
    public let contentType: String
    public let fileName: String?
    /// A voice message's length in milliseconds.
    public let durationMs: Int64?
    public let viewOnce: Bool

    public init(content: Content, contentType: String, fileName: String?, durationMs: Int64?, viewOnce: Bool) {
        self.content = content
        self.contentType = contentType
        self.fileName = fileName
        self.durationMs = durationMs
        self.viewOnce = viewOnce
    }
}

/// The attachment upload path (MSGR-5.5-IOS), in order:
/// 1. every `image/*` is re-encoded WITHOUT metadata and downscaled (`ImageMetadataStripper`) — the only way an image
///    is sent, so no UI path can skip it; a GIF (by its bytes) is re-encoded as a GIF instead, keeping its animation
///    (`GIFSanitizer`, MSGR-5.15-IOS);
/// 2. the sealed size is checked against the server's cap (`AttachmentLimits`): over it is `.attachmentTooLarge`
///    BEFORE any request;
/// 3. a fresh key and base nonce seal the bytes (`AttachmentCipher`) into a protected outbox file — only ciphertext
///    touches the disk or the network;
/// 4. `POST /attachments/upload-url` with the exact ciphertext length (429 → `.rateLimited(retryAfter:)`), then the
///    PUT of the outbox file to the presigned URL with exactly the signed headers;
/// 5. the row is stored (a non-view-once file is kept locally, re-sealed under its own per-file key; a view-once
///    original never is) and the attachment document — key, nonce and digest inside — is submitted like a text and
///    marked `sent`. The outbox file is deleted on every path.
extension MessageSender {
    @discardableResult
    public func sendAttachment(
        conversationID: String,
        body: String? = nil,
        source: OutgoingAttachmentSource
    ) async throws(MessageSendFailure) -> String {
        _ = try localAddress()
        let recipient = try storage { try messages.recipientAci(conversationID: conversationID) }
        let stored = try await storeOutgoingAttachment(
            conversationID: conversationID, body: body, source: source, groupId: nil
        )
        try await submit(stored.document, timestamp: stored.timestamp, to: recipient)
        try storage { try messages.markSent(messageID: stored.messageID) }
        return stored.messageID
    }

    /// The front half every attachment send shares (steps 1–5 up to the submit): what was stored and must be sent.
    struct StoredOutgoingAttachment {
        let messageID: String
        let timestamp: Int64
        let document: ContentDocument
    }

    /// Strips, caps, seals and uploads `source`, stores the outgoing row (with the sender's local copy) in
    /// `conversationID` and returns it with the attachment document to submit — carrying `groupId` for a group
    /// fan-out (MSGR-6.12-IOS), nil for 1:1. Nothing is submitted here.
    func storeOutgoingAttachment(
        conversationID: String,
        body: String?,
        source: OutgoingAttachmentSource,
        groupId: String?
    ) async throws(MessageSendFailure) -> StoredOutgoingAttachment {
        let prepared = try Self.prepare(source)
        guard AttachmentLimits.fits(plaintextCount: prepared.size) else { throw .attachmentTooLarge }

        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let outbox = attachmentStore.outbox.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
        defer { try? FileManager.default.removeItem(at: outbox) }
        let upload = try await upload(prepared.content, through: outbox, key: key, nonce: nonce)

        let local = source.viewOnce ? nil : keepLocalCopy(of: prepared.content)
        let file = ContentDocument.Attachment(
            attachmentId: upload.target.attachmentId,
            contentType: prepared.contentType,
            digest: upload.sealed.digest,
            duration: source.durationMs,
            fileName: prepared.fileName,
            height: prepared.height,
            key: key,
            nonce: nonce,
            size: upload.sealed.plaintextSize,
            viewOnce: source.viewOnce,
            width: prepared.width
        )
        let timer = try storage { try messages.timerSeconds(conversationID: conversationID) }
        let timestamp = nextTimestamp()
        let id: String
        do {
            id = try storage {
                try messages.insertOutgoingAttachment(
                    conversationID: conversationID,
                    body: body,
                    attachments: [Self.row(for: file, local: local)],
                    timestamp: timestamp
                )
            }
        } catch {
            if let local {
                try? attachmentStore.delete(fileID: local.fileID)
            }
            throw error
        }
        let document = ContentDocument.attachment(
            timestamp: timestamp,
            body: body,
            attachments: [file],
            expireTimerSeconds: timer,
            groupId: groupId
        )
        return StoredOutgoingAttachment(messageID: id, timestamp: timestamp, document: document)
    }

    /// Where an attachment's ciphertext went: the server-minted target and what sealing produced.
    struct Upload {
        let target: AttachmentUploadTarget
        let sealed: SealedAttachment
    }

    /// Seals `content` into `outbox`, asks for an upload URL for exactly its ciphertext length and PUTs it there (also
    /// a link preview's thumbnail, MSGR-5.13-IOS).
    func upload(
        _ content: OutgoingAttachmentSource.Content,
        through outbox: URL,
        key: Data,
        nonce: Data
    ) async throws(MessageSendFailure) -> Upload {
        let sealed = try sealCapped(content, to: outbox, key: key, nonce: nonce)
        let target = try await uploadSealed(sealed, from: outbox)
        return Upload(target: target, sealed: sealed)
    }

    /// Seals `content` into `outbox` and checks the sealed size against the cap — no request yet.
    func sealCapped(
        _ content: OutgoingAttachmentSource.Content,
        to outbox: URL,
        key: Data,
        nonce: Data
    ) throws(MessageSendFailure) -> SealedAttachment {
        let sealed = try seal(content, to: outbox, key: key, nonce: nonce)
        guard sealed.ciphertextSize <= AttachmentLimits.maxCiphertextBytes else { throw .attachmentTooLarge }
        return sealed
    }

    /// The network half of `upload`: asks for an upload URL for exactly the sealed length and PUTs `outbox` there.
    func uploadSealed(
        _ sealed: SealedAttachment,
        from outbox: URL
    ) async throws(MessageSendFailure) -> AttachmentUploadTarget {
        let target: AttachmentUploadTarget
        do throws(MsgrAPIError) {
            target = try await client.requestAttachmentUpload(contentLength: sealed.ciphertextSize)
        } catch {
            throw Self.uploadURLFailure(error)
        }
        do throws(MsgrAPIError) {
            try await transport.put(fileAt: outbox, to: target.url, headers: target.headers)
        } catch {
            throw .attachmentUploadFailed
        }
        return target
    }

    /// The sender's row for `file`: no transport key is kept; a view-once original is `consumed` (never kept), any
    /// other file `stored` under its local copy (or `failed` when the copy could not be written).
    static func row(for file: ContentDocument.Attachment, local: AttachmentLocalFile?) -> NewAttachment {
        NewAttachment(
            remoteID: file.attachmentId,
            contentType: file.contentType,
            fileName: file.fileName,
            size: file.size,
            durationMs: file.duration,
            width: file.width,
            height: file.height,
            viewOnce: file.viewOnce,
            digest: file.digest,
            localFile: local,
            state: file.viewOnce ? .consumed : (local == nil ? .failed : .stored)
        )
    }

    /// The bytes that will be sealed, after image stripping, with their plaintext size.
    struct PreparedAttachment {
        let content: OutgoingAttachmentSource.Content
        let size: Int64
        let contentType: String
        let fileName: String?
        let width: Int?
        let height: Int?
    }

    /// Metadata stripping is decided by the BYTES as well as the declared type: a photo picked from Files with no (or
    /// the wrong) extension arrives as `application/octet-stream` and must still lose its GPS / EXIF.
    static func prepare(_ source: OutgoingAttachmentSource) throws(MessageSendFailure) -> PreparedAttachment {
        try prepare(source, maxPixel: AttachmentLimits.maxImagePixel)
    }

    /// `prepare` with the photo's long-edge limit: the standard `AttachmentLimits.maxImagePixel` (2048 px), or — for an
    /// HD camera send (MSGR-31.6-IOS) — `Int.max`, which keeps the original resolution (the stripper never upscales).
    /// Either way the photo is re-encoded from its decoded pixels with no metadata dictionary.
    static func prepare(
        _ source: OutgoingAttachmentSource,
        maxPixel: Int
    ) throws(MessageSendFailure) -> PreparedAttachment {
        guard source.contentType.lowercased().hasPrefix("image/") || isImage(source.content) else {
            let size: Int64
            switch source.content {
            case let .data(data):
                size = Int64(data.count)
            case let .file(url):
                guard let bytes = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
                    throw .attachmentUploadFailed
                }
                size = bytes.int64Value
            }
            return PreparedAttachment(
                content: source.content,
                size: size,
                contentType: source.contentType,
                fileName: source.fileName,
                width: nil,
                height: nil
            )
        }
        let original: Data
        switch source.content {
        case let .data(data):
            original = data
        case let .file(url):
            guard let data = try? Data(contentsOf: url) else { throw .attachmentUploadFailed }
            original = data
        }
        if GIFSanitizer.isGIF(original) {
            // MSGR-5.15-IOS: a GIF (by its bytes) keeps its frames, delays and loop count — re-encoded as a GIF with
            // nothing else — and its type, which only the encrypted content document ever carries.
            guard let gif = try? GIFSanitizer.sanitize(original) else { throw .attachmentUploadFailed }
            return PreparedAttachment(
                content: .data(gif.data),
                size: Int64(gif.data.count),
                contentType: GIFSanitizer.contentType,
                fileName: source.fileName.map(Self.gifName),
                width: gif.width,
                height: gif.height
            )
        }
        guard let stripped = try? ImageMetadataStripper.strip(original, maxPixel: maxPixel) else {
            throw .attachmentUploadFailed
        }
        return PreparedAttachment(
            content: .data(stripped.data),
            size: Int64(stripped.data.count),
            contentType: "image/jpeg",
            fileName: source.fileName.map(Self.jpegName),
            width: stripped.width,
            height: stripped.height
        )
    }

    static func isImage(_ content: OutgoingAttachmentSource.Content) -> Bool {
        switch content {
        case let .data(data): ImageMetadataStripper.isImage(data)
        case let .file(url): ImageMetadataStripper.isImage(at: url)
        }
    }

    /// `name` with its extension replaced by `jpg` (the stripped image is always a JPEG).
    static func jpegName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return (base.isEmpty ? "photo" : base) + ".jpg"
    }

    /// `name` with its extension replaced by `gif` (a sanitized GIF is always a GIF, MSGR-5.15-IOS).
    static func gifName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return (base.isEmpty ? "animation" : base) + ".gif"
    }

    /// What a failed `POST /attachments/upload-url` means for the user.
    static func uploadURLFailure(_ error: MsgrAPIError) -> MessageSendFailure {
        switch error {
        case let .rateLimited(retryAfter): .rateLimited(retryAfter: retryAfter)
        case .missingCredential: .missingCredential
        case .invalidAttachmentID, .insecureObjectURL: .attachmentUploadFailed
        default: .network
        }
    }

    private func seal(
        _ content: OutgoingAttachmentSource.Content,
        to outbox: URL,
        key: Data,
        nonce: Data
    ) throws(MessageSendFailure) -> SealedAttachment {
        do {
            switch content {
            case let .data(data):
                return try AttachmentCipher.seal(data, to: outbox, key: key, nonce: nonce)
            case let .file(url):
                return try AttachmentCipher.seal(fileAt: url, to: outbox, key: key, nonce: nonce)
            }
        } catch {
            throw .attachmentUploadFailed
        }
    }

    /// The sender's own copy, re-sealed under a fresh per-file key; nil when it could not be written (the message is
    /// still sent, and its row reads as failed on this device).
    func keepLocalCopy(of content: OutgoingAttachmentSource.Content) -> AttachmentLocalFile? {
        switch content {
        case let .data(data): try? attachmentStore.storeOutgoing(plaintext: data)
        case let .file(url): try? attachmentStore.storeOutgoing(fileAt: url)
        }
    }
}
