import Foundation
import MsgrCore

/// What the conversation screen asks the messaging layer to do. The app shell fills it with MsgrProtocol's
/// `MessageSender` and `ReadReceiptCoordinator` (`LiveConversationMessaging`); this module never links MsgrProtocol,
/// MsgrAPI or LibSignalClient, so the screen itself cannot reach the network or a key.
///
/// Implementations apply the privacy preferences (read receipts, typing indicators); the screen calls every method
/// regardless and never sees the plaintext leave.
public protocol ConversationMessaging: Sendable {
    /// Stores and sends `body` (quoting `quoteMessageID` when given) to the conversation's peer.
    func sendText(conversationID: String, body: String, quoteMessageID: String?) async throws
    /// The conversation is on screen and the app is active: send read receipts (when on) and mark unread rows read.
    func conversationViewed(conversationID: String) async throws
    /// Tell the peer typing started or stopped (when Typing indicators is on).
    func sendTyping(_ action: TypingAction, conversationID: String) async throws
    /// Reset secure session (offered on an Undecryptable row, MSGR-4.7-IOS): archive every session with the peer so
    /// the next send starts fresh ones.
    func resetSecureSession(conversationID: String) async throws
    /// The conversation was opened (MSGR-2.9-IOS): the shell re-fetches the peer's profile when it is stale, so an
    /// edited name reaches the header and the chat row. Best-effort; the default does nothing.
    func conversationOpened(conversationID: String) async
    /// Strips (images), seals, uploads and sends `draft` to the conversation's peer (MSGR-5.5-IOS). Throws
    /// `AttachmentSendRefusal` — `.tooLarge`, `.rateLimited(retryAfter:)` or `.failed` — never an underlying error.
    func sendAttachment(conversationID: String, draft: AttachmentDraft) async throws
    /// Downloads the conversation's pending incoming attachments into the encrypted store (the screen opened).
    func fetchPendingAttachments(conversationID: String) async
    /// Disappearing messages (MSGR-5.3-IOS): set the conversation's timer to `seconds` (0 = Off), store the
    /// "You set disappearing messages to …" row and tell the peer (a `timerUpdate` document).
    func setTimer(conversationID: String, seconds: Int) async throws
}

public extension ConversationMessaging {
    func conversationOpened(conversationID _: String) async {}
}

/// One file the user picked or recorded, as the screen hands it to the messaging layer (MSGR-5.5-IOS). The bytes are
/// in memory (a photo, a recording) or in a file the picker handed over; nothing here is ever logged.
public struct AttachmentDraft: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case data(Data)
        case file(URL)
    }

    public let content: Content
    public let contentType: String
    public let fileName: String?
    /// The plaintext size, for the early "too large" check.
    public let byteCount: Int64
    /// A voice message's length in milliseconds.
    public let durationMs: Int64?
    public var viewOnce: Bool
    /// Whether `.file` is a private copy the screen made (a picked document): deleted once sent or cancelled.
    public let ownsFile: Bool

    public init(
        content: Content,
        contentType: String,
        fileName: String?,
        byteCount: Int64,
        durationMs: Int64? = nil,
        viewOnce: Bool = false,
        ownsFile: Bool = false
    ) {
        self.content = content
        self.contentType = contentType
        self.fileName = fileName
        self.byteCount = byteCount
        self.durationMs = durationMs
        self.viewOnce = viewOnce
        self.ownsFile = ownsFile
    }

    /// Deletes the private copy, when this draft owns one.
    func discardOwnedFile() {
        guard ownsFile, case let .file(url) = content else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Whether View once is offered: images only.
    public var isImage: Bool {
        contentType.lowercased().hasPrefix("image/")
    }
}

/// Why an attachment was not sent, as the screen shows it. Feature-owned so the screen never sees a protocol error.
public enum AttachmentSendRefusal: Error, Equatable, Sendable {
    /// Over the 100 MiB cap: "This file is too large".
    case tooLarge
    /// The server rate-limited uploads; `retryAfter` seconds when it named a delay.
    case rateLimited(retryAfter: Int64?)
    /// Anything else (offline, the upload failed): "Message not sent."
    case failed
}

/// Messaging that does nothing: previews, the UI-test launch (which must never reach a server), and a shell without a
/// registered device.
public struct NoopConversationMessaging: ConversationMessaging {
    public init() {}

    public func sendText(conversationID _: String, body _: String, quoteMessageID _: String?) async throws {}

    public func conversationViewed(conversationID _: String) async throws {}

    public func sendTyping(_: TypingAction, conversationID _: String) async throws {}

    public func resetSecureSession(conversationID _: String) async throws {}

    public func sendAttachment(conversationID _: String, draft _: AttachmentDraft) async throws {}

    public func fetchPendingAttachments(conversationID _: String) async {}

    public func setTimer(conversationID _: String, seconds _: Int) async throws {}
}
