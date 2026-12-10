import Foundation
import MsgrCore

extension ContentDocument.Wire {
    /// The `attachment` kind's decode, kept beside its files for ContentDocument.swift's length limit; nil (so
    /// `.unsupported`) unless there is a timestamp and at least one file, every file is well formed and the timer is
    /// not negative. MSGR-6.12-IOS: a present `groupId` must be one UUID (the typing rule), kept lowercased; absent, it
    /// is a 1:1 attachment.
    var attachmentDocument: ContentDocument? {
        guard let timestamp, let wires = attachments, !wires.isEmpty else { return nil }
        let parsed = wires.compactMap(\.attachment)
        guard parsed.count == wires.count else { return nil }
        if let expireTimerSeconds, expireTimerSeconds < 0 {
            return nil
        }
        let group = groupId.flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        guard groupId == nil || group != nil else { return nil }
        return .attachment(
            timestamp: timestamp,
            body: body,
            attachments: parsed,
            expireTimerSeconds: expireTimerSeconds,
            groupId: group
        )
    }
}

public extension ContentDocument {
    /// One file of an attachment document (MSGR-5.5-IOS; docs/content-schema.md). The `key` and base `nonce` are the
    /// chunked-AEAD key material (`AttachmentCipher`) the object-store ciphertext was sealed under: they travel ONLY
    /// here, inside the Signal-encrypted envelope, never to the relay. `digest` is the SHA-256 of that ciphertext,
    /// which the receiver verifies before decrypting.
    ///
    /// Units: `size` is the PLAINTEXT byte count; `duration` integer milliseconds (a voice message); `width` / `height`
    /// pixels (an image). On the wire `key`, `nonce` and `digest` are standard base64 with padding.
    struct Attachment: Equatable, Sendable {
        public let attachmentId: String
        public let contentType: String
        public let digest: Data
        public let duration: Int64?
        public let fileName: String?
        public let height: Int?
        public let key: Data
        public let nonce: Data
        public let size: Int64
        public let viewOnce: Bool
        public let width: Int?
        /// A picked video's lifetime in seconds, measured from the attachment message's send timestamp.
        public let expireAfterSendSeconds: Int?

        public init(
            attachmentId: String,
            contentType: String,
            digest: Data,
            duration: Int64? = nil,
            fileName: String? = nil,
            height: Int? = nil,
            key: Data,
            nonce: Data,
            size: Int64,
            viewOnce: Bool,
            width: Int? = nil,
            expireAfterSendSeconds: Int? = nil
        ) {
            self.attachmentId = attachmentId
            self.contentType = contentType
            self.digest = digest
            self.duration = duration
            self.fileName = fileName
            self.height = height
            self.key = key
            self.nonce = nonce
            self.size = size
            self.viewOnce = viewOnce
            self.width = width
            self.expireAfterSendSeconds = expireAfterSendSeconds
        }
    }
}

/// One file's JSON shape (`ContentDocument.Attachment` on the wire): every field optional, so decoding never fails on
/// an
/// absent one; binary fields as base64 strings; nil fields are omitted when encoding, never `null`.
struct AttachmentWire: Codable {
    var attachmentId: String?
    var contentType: String?
    var digest: String?
    var duration: Int64?
    var expireAfterSendSeconds: Int?
    var fileName: String?
    var height: Int?
    var key: String?
    var nonce: String?
    var size: Int64?
    var viewOnce: Bool?
    var width: Int?

    init(_ attachment: ContentDocument.Attachment) {
        attachmentId = attachment.attachmentId
        contentType = attachment.contentType
        digest = attachment.digest.base64EncodedString()
        duration = attachment.duration
        expireAfterSendSeconds = attachment.expireAfterSendSeconds
        fileName = attachment.fileName
        height = attachment.height
        key = attachment.key.base64EncodedString()
        nonce = attachment.nonce.base64EncodedString()
        size = attachment.size
        viewOnce = attachment.viewOnce
        width = attachment.width
    }

    /// The file, or nil when a required field is missing or out of shape (see `ContentDocument`).
    var attachment: ContentDocument.Attachment? {
        guard let attachmentId, let id = UUID(uuidString: attachmentId),
              let contentType, !contentType.isEmpty,
              let digest = digest.flatMap({ Data(base64Encoded: $0) }), digest.count == 32,
              let key = key.flatMap({ Data(base64Encoded: $0) }), key.count == AttachmentCipher.keySize,
              let nonce = nonce.flatMap({ Data(base64Encoded: $0) }), nonce.count == AttachmentCipher.nonceSize,
              let size, size >= 0,
              let viewOnce
        else { return nil }
        if let duration, duration < 0 {
            return nil
        }
        if let expiry = expireAfterSendSeconds {
            guard contentType.lowercased().hasPrefix("video/"), !viewOnce,
                  (1 ... DisappearingTimer.day).contains(expiry)
            else { return nil }
        }
        return ContentDocument.Attachment(
            attachmentId: id.uuidString.lowercased(),
            contentType: contentType,
            digest: digest,
            duration: duration,
            fileName: fileName,
            height: height,
            key: key,
            nonce: nonce,
            size: size,
            viewOnce: viewOnce,
            width: width,
            expireAfterSendSeconds: expireAfterSendSeconds
        )
    }
}
