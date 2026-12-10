import Foundation

/// Where an attachment's file is. Mirrors the `attachments.state` CHECK constraint (v8).
public enum AttachmentState: String, Equatable, Sendable {
    /// Incoming, not downloaded yet: the transport key is still held, the download will be (re)tried.
    case pending
    /// On disk, re-sealed under its own per-file key (`local_file`, `file_key`, `file_nonce`).
    case stored
    /// The download's digest or tag did not verify ("Couldn't open attachment"); nothing is kept.
    case failed
    /// A view-once file that was opened and deleted, or a view-once original the sender never kept.
    case consumed
}

/// How the conversation screen draws an attachment, derived from its content type (never trusted further than that).
public enum AttachmentPresentation: Equatable, Sendable {
    /// `image/*`.
    case image
    /// `audio/*` carrying a duration: a recorded voice message.
    case voice
    /// A video playable in the conversation.
    case video
    /// Anything else: an icon, the file name and its size.
    case file

    public init(contentType: String, durationMs: Int64?, fileName: String? = nil) {
        let type = contentType.lowercased()
        let isNativeVideo = type == "video/mp4" || type == "video/quicktime"
        if type.hasPrefix("image/") {
            self = .image
        } else if isNativeVideo, durationMs != nil, fileName?.isEmpty != false {
            self = .video
        } else if type.hasPrefix("audio/"), durationMs != nil {
            self = .voice
        } else {
            self = .file
        }
    }
}

/// One file of an attachment message as the protocol layer writes it (`insertOutgoingAttachment`,
/// `IncomingContent.attachment`). `digest` is the SHA-256 of the transport ciphertext; `transportKey` /
/// `transportNonce`
/// are the key and base nonce the sender put inside the Signal envelope (incoming, until stored); `localFile` with
/// `fileKey` / `fileNonce` is the re-sealed copy on disk.
public struct NewAttachment: Equatable, Sendable {
    public var remoteID: String?
    public var contentType: String
    public var fileName: String?
    /// Plaintext bytes.
    public var size: Int64
    public var durationMs: Int64?
    public var width: Int?
    public var height: Int?
    public var viewOnce: Bool
    public var digest: Data
    public var transportKey: Data?
    public var transportNonce: Data?
    public var localFile: AttachmentLocalFile?
    public var state: AttachmentState
    /// A video's lifetime measured from send. The message row stores its resulting absolute expiry.
    public var expireAfterSendSeconds: Int?

    public init(
        remoteID: String?,
        contentType: String,
        fileName: String? = nil,
        size: Int64,
        durationMs: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        viewOnce: Bool = false,
        digest: Data,
        transportKey: Data? = nil,
        transportNonce: Data? = nil,
        localFile: AttachmentLocalFile? = nil,
        state: AttachmentState,
        expireAfterSendSeconds: Int? = nil
    ) {
        self.remoteID = remoteID
        self.contentType = contentType
        self.fileName = fileName
        self.size = size
        self.durationMs = durationMs
        self.width = width
        self.height = height
        self.viewOnce = viewOnce
        self.digest = digest
        self.transportKey = transportKey
        self.transportNonce = transportNonce
        self.localFile = localFile
        self.state = state
        self.expireAfterSendSeconds = expireAfterSendSeconds
    }
}

/// A file in the encrypted attachment store: its name (a UUID under Application Support/attachments/) and the
/// per-file key and base nonce it is sealed under. The key exists only here and in the SQLCipher `attachments` row.
public struct AttachmentLocalFile: Equatable, Sendable {
    public let fileID: String
    public let key: Data
    public let nonce: Data

    public init(fileID: String, key: Data, nonce: Data) {
        self.fileID = fileID
        self.key = key
        self.nonce = nonce
    }
}

/// One stored attachment row, for the protocol layer and the shell's local access (downloads, decrypting a file to
/// show it). Carries keys: it never reaches the conversation screen, which gets `AttachmentDescriptor`.
public struct AttachmentRecord: Equatable, Sendable {
    public let messageID: String
    public let position: Int
    public let direction: MessageDirection
    public let remoteID: String?
    public let contentType: String
    public let fileName: String?
    public let size: Int64
    public let durationMs: Int64?
    public let viewOnce: Bool
    public let digest: Data
    public let transportKey: Data?
    public let transportNonce: Data?
    public let localFile: AttachmentLocalFile?
    public let state: AttachmentState
    public let waveform: [UInt8]?
}

/// An attachment as the conversation screen sees it: what to draw, never a key, a remote id, a digest or an aci.
public struct AttachmentDescriptor: Equatable, Sendable {
    public let position: Int
    public let contentType: String
    public let fileName: String?
    /// Plaintext bytes.
    public let size: Int64
    public let durationMs: Int64?
    public let width: Int?
    public let height: Int?
    public let viewOnce: Bool
    public let state: AttachmentState
    /// A voice message's bars once computed; nil before.
    public let waveform: [UInt8]?

    public var presentation: AttachmentPresentation {
        AttachmentPresentation(contentType: contentType, durationMs: durationMs, fileName: fileName)
    }

    public init(
        position: Int,
        contentType: String,
        fileName: String?,
        size: Int64,
        durationMs: Int64?,
        width: Int?,
        height: Int?,
        viewOnce: Bool,
        state: AttachmentState,
        waveform: [UInt8]?
    ) {
        self.position = position
        self.contentType = contentType
        self.fileName = fileName
        self.size = size
        self.durationMs = durationMs
        self.width = width
        self.height = height
        self.viewOnce = viewOnce
        self.state = state
        self.waveform = waveform
    }
}

/// The chat list's one-line summary of a latest message that carries an attachment and no caption.
public enum AttachmentSummary: Equatable, Sendable {
    case photo
    case viewOncePhoto
    case voiceMessage
    case video
    case file(name: String?)

    public init(contentType: String, durationMs: Int64?, viewOnce: Bool, fileName: String?) {
        switch AttachmentPresentation(contentType: contentType, durationMs: durationMs, fileName: fileName) {
        case .image: self = viewOnce ? .viewOncePhoto : .photo
        case .voice: self = .voiceMessage
        case .video: self = .video
        case .file: self = .file(name: fileName)
        }
    }
}
