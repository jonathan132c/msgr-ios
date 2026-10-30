import Foundation
import MsgrCore

/// Part 0 of a history archive (MSGR-7.6-IOS, docs/history-transfer.md): every conversation and text message, and the
/// list of media parts. Canonical JSON (sorted keys, no whitespace, `/` unescaped); an optional field is OMITTED when
/// absent, never `null`. Field names are the wire names.
public struct HistoryArchiveManifest: Codable, Equatable, Sendable {
    /// One conversation. `kind` is `direct | group | noteToSelf`.
    public struct Conversation: Codable, Equatable, Sendable {
        public let id: String
        public let kind: String
        public let title: String?
        public let peerAci: String?

        public init(id: String, kind: String, title: String?, peerAci: String?) {
            self.id = id
            self.kind = kind
            self.title = title
            self.peerAci = peerAci
        }
    }

    /// One text message. `direction` is `incoming | outgoing`.
    public struct Message: Codable, Equatable, Sendable {
        public let id: String
        public let conversationId: String
        public let timestamp: Int64
        public let direction: String
        public let senderAci: String?
        public let body: String?

        public init(
            id: String,
            conversationId: String,
            timestamp: Int64,
            direction: String,
            senderAci: String?,
            body: String?
        ) {
            self.id = id
            self.conversationId = conversationId
            self.timestamp = timestamp
            self.direction = direction
            self.senderAci = senderAci
            self.body = body
        }
    }

    /// One media file: its plaintext is archive part `part` (1 …).
    public struct Media: Codable, Equatable, Sendable {
        public let part: UInt32
        public let messageId: String
        public let position: Int
        public let contentType: String
        public let fileName: String?
        public let size: Int64
        public let durationMs: Int64?

        public init(
            part: UInt32,
            messageId: String,
            position: Int,
            contentType: String,
            fileName: String?,
            size: Int64,
            durationMs: Int64?
        ) {
            self.part = part
            self.messageId = messageId
            self.position = position
            self.contentType = contentType
            self.fileName = fileName
            self.size = size
            self.durationMs = durationMs
        }
    }

    public let v: Int
    public let archiveId: String
    public let aci: String
    public let deviceId: Int
    public let createdAt: Int64
    public let expiresAt: Int64
    public let mediaCutoff: Int64
    public let conversations: [Conversation]
    public let messages: [Message]
    public let media: [Media]

    public init(
        archiveId: String,
        aci: String,
        deviceId: Int,
        createdAt: Int64,
        mediaCutoff: Int64,
        conversations: [Conversation],
        messages: [Message],
        media: [Media]
    ) {
        v = HistoryTransferRules.version
        self.archiveId = archiveId
        self.aci = aci
        self.deviceId = deviceId
        self.createdAt = createdAt
        expiresAt = HistoryTransferRules.expiresAt(createdAt: createdAt)
        self.mediaCutoff = mediaCutoff
        self.conversations = conversations
        self.messages = messages
        self.media = media
    }

    /// The canonical bytes.
    public func encoded() -> Data {
        HistoryArchiveCodec.encode(self)
    }
}

/// The archive's last part (sealed under the part key of index `HistoryArchiver.indexPart`): where every other part
/// was uploaded, its exact ciphertext size and SHA-256 — checked BEFORE a part is decrypted, so a transport failure
/// (`digestMismatch`) is told apart from tampering (`authenticationFailed`).
public struct HistoryArchiveIndex: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public let index: UInt32
        public let attachmentId: String
        public let size: Int64
        /// Base64 SHA-256 of the part's ciphertext.
        public let digest: Data

        public init(index: UInt32, attachmentId: String, size: Int64, digest: Data) {
            self.index = index
            self.attachmentId = attachmentId
            self.size = size
            self.digest = digest
        }
    }

    public let v: Int
    public let archiveId: String
    public let parts: [Part]

    public init(archiveId: String, parts: [Part]) {
        v = HistoryTransferRules.version
        self.archiveId = archiveId
        self.parts = parts
    }

    /// The canonical bytes.
    public func encoded() -> Data {
        HistoryArchiveCodec.encode(self)
    }
}

/// The canonical JSON both archive documents use.
enum HistoryArchiveCodec {
    static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dataEncodingStrategy = .base64
        guard let data = try? encoder.encode(value) else {
            preconditionFailure("a history archive document failed to encode")
        }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .base64
        return try? decoder.decode(type, from: data)
    }
}
