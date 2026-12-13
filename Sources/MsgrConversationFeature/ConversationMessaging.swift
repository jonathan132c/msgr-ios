import Foundation
import MsgrCore

/// What the conversation screen asks the messaging layer to do. The app shell fills it with MsgrProtocol's
/// `MessageSender` and `ReadReceiptCoordinator` (`LiveConversationMessaging`); this module never links MsgrProtocol,
/// MsgrAPI or LibSignalClient, so the screen itself cannot reach the network or a key.
///
/// Implementations apply the privacy preferences (read receipts, typing indicators) and the message-request gate
/// (MSGR-5.7-IOS: nothing is sent to a pending request or a blocked peer); the screen calls every method regardless
/// and never sees the plaintext leave. No method takes an aci: the implementation resolves the peer from the
/// conversation id, so the screen never holds one.
public protocol ConversationMessaging: Sendable {
    /// Reserves the local row identity before send() clears the composer (MSGR-21.2-IOS). Nil means the adapter
    /// performs an action without an outgoing row (previews and DEBUG fixture commands).
    func outgoingTextID(for body: String, linkPreview: LinkPreviewDraft?) -> String?

    /// Stores and sends `body` (quoting `quoteMessageID` when given) to the conversation's peer, with `linkPreview` —
    /// the draft's generated card (MSGR-5.13-IOS), nil for a text-only send — inside the encrypted document. No
    /// default: every implementation must decide what it does with a card. When supplied, `messageID` MUST be used
    /// for the stored row so the composer's pending bubble reconciles by identity, never by matching its body.
    func sendText(
        conversationID: String,
        body: String,
        quoteMessageID: String?,
        linkPreview: LinkPreviewDraft?,
        messageID: String?
    ) async throws
    /// The conversation is on screen and the app is active: send read receipts (when on) and mark unread rows read.
    func conversationViewed(conversationID: String) async throws
    /// Tell the peer typing started or stopped (when Typing indicators is on).
    func sendTyping(_ action: TypingAction, conversationID: String) async throws
    /// Reset secure session (offered on an Undecryptable row, MSGR-4.7-IOS): archive every session with the peer so
    /// the next send starts fresh ones.
    func resetSecureSession(conversationID: String) async throws

    // MARK: MSGR-5.7-IOS

    /// Reacts to `messageID` with `emoji` (replacing this user's earlier reaction), or takes it back (`remove`).
    func sendReaction(conversationID: String, messageID: String, emoji: String, remove: Bool) async throws
    /// Replaces the body of this user's own text `messageID` (within 24 h of it) with `body`.
    func sendEdit(conversationID: String, messageID: String, body: String) async throws
    /// Pins (at most 3 per chat) or unpins `messageID` for both sides.
    func sendPin(conversationID: String, messageID: String, unpin: Bool) async throws
    /// Accept a message request: the chat joins the list and the held delivery receipts are sent.
    func acceptRequest(conversationID: String) async throws
    /// Block the peer: on the server (`PUT /accounts/blocks/{aci}`), then locally.
    func block(conversationID: String) async throws
    /// Unblock the peer: on the server (`DELETE /accounts/blocks/{aci}`), then locally.
    func unblock(conversationID: String) async throws
    /// Report: block, then delete the conversation's messages and record the report on this device only.
    func report(conversationID: String) async throws
    /// The conversation was opened (MSGR-2.9-IOS): the shell re-fetches the peer's profile when it is stale, so an
    /// edited name reaches the header and the chat row. Best-effort; the default does nothing.
    func conversationOpened(conversationID: String) async
    /// Strips (images), seals, uploads and sends `draft` to the conversation's peer (MSGR-5.5-IOS). Throws
    /// `AttachmentSendRefusal` — `.tooLarge`, `.rateLimited(retryAfter:)` or `.failed` — never an underlying error.
    func sendAttachment(conversationID: String, draft: AttachmentDraft) async throws
    /// Downloads the conversation's pending incoming attachments into the encrypted store (the screen opened).
    func fetchPendingAttachments(conversationID: String) async
    /// Retries one ordinary pending photo through the encrypted download pipeline.
    func retryAttachment(conversationID: String, messageID: String, position: Int) async
    /// Disappearing messages (MSGR-5.3-IOS): set the conversation's timer to `seconds` (0 = Off), store the
    /// "You set disappearing messages to …" row and tell the peer (a `timerUpdate` document).
    func setTimer(conversationID: String, seconds: Int) async throws

    // MARK: MSGR-8.3-IOS

    /// Places a voice call to the conversation's 1:1 peer and presents the call screen. Throws when no call can be
    /// placed (a group, a pending request, a blocked peer, another call active, no relay credentials).
    func startVoiceCall(conversationID: String) async throws

    // MARK: MSGR-8.4-IOS

    /// Places a video call to the conversation's 1:1 peer through the same call coordinator (camera access asked in
    /// context; denied leaves an audio call) and presents the call screen. Throws like `startVoiceCall`.
    func startVideoCall(conversationID: String) async throws

    // MARK: MSGR-5.13-IOS

    /// Whether the composer may build a card at all: the stored "Generate link previews" preference, the consent gate.
    /// False while it cannot be read (fail closed: no fetch).
    func linkPreviewsEnabled() async -> Bool
    /// Fetches `url`'s preview metadata on THIS device, only for the sender's own draft (automatically after its
    /// debounce since MSGR-5.20-IOS). Throws
    /// `LinkPreviewRefusal` — never an underlying error — and refuses (`.disabled`) without fetching while the
    /// preference is off or unreadable. Cancelling the calling task stops the fetch (`CancellationError`).
    func generateLinkPreview(conversationID: String, url: URL) async throws -> LinkPreviewDraft

    // MARK: MSGR-18.2-IOS

    /// The contact profile's Mute notifications: stores `muted` as the conversation's flag. Local only — no request
    /// leaves the device. No default: an implementation that silently ignored it would leave the row stuck.
    func setMuted(conversationID: String, muted: Bool) async throws

    // MARK: MSGR-18.5-IOS

    /// The contact profile's nickname sheet: stores `nickname` (already a valid `ContactNickname` value; nil removes
    /// it) as the private nickname of the conversation's peer, retitles the conversation everywhere and syncs it to
    /// this account's OTHER devices only — never to the peer. No default: an implementation that silently ignored it
    /// would leave the sheet saving nothing.
    func setNickname(conversationID: String, nickname: String?) async throws

    // MARK: MSGR-29.2-IOS

    /// The change-chat-background flow: imports `photoURL` (a photo the user picked; nil restores the default
    /// background) as the conversation's background, in the local encrypted store. The implementation strips the
    /// photo's metadata before it is stored. Local only — no request leaves the device. No default: an implementation
    /// that silently ignored it would leave the flow applying nothing.
    func setChatBackground(conversationID: String, photoURL: URL?) async throws

    // MARK: MSGR-33.10-IOS

    /// The contact profile's Require screenshot blocking: stores this account's requirement of the peer, tells the
    /// peer's devices (a `screenshotPolicy` document) and this account's other devices (its `sentSync`). Throws when
    /// the send failed; the local change is kept (every later text carries it again). No default: an implementation
    /// that silently ignored it would leave the switch doing nothing.
    func setScreenshotRequirement(_ on: Bool, conversationID: String) async throws
}

public extension ConversationMessaging {
    func outgoingTextID(for _: String, linkPreview _: LinkPreviewDraft?) -> String? {
        UUID().uuidString.lowercased()
    }

    /// Non-composer callers need no pending row; the messaging layer allocates their stored identity as before.
    func sendText(
        conversationID: String,
        body: String,
        quoteMessageID: String?,
        linkPreview: LinkPreviewDraft?
    ) async throws {
        try await sendText(
            conversationID: conversationID,
            body: body,
            quoteMessageID: quoteMessageID,
            linkPreview: linkPreview,
            messageID: nil
        )
    }

    func conversationOpened(conversationID _: String) async {}
    func retryAttachment(conversationID _: String, messageID _: String, position _: Int) async {}
}

/// One file the user picked or recorded, as the screen hands it to the messaging layer (MSGR-5.5-IOS). The bytes are
/// in memory (a photo, a recording) or in a file the picker handed over; nothing here is ever logged.
public struct AttachmentDraft: Hashable, Sendable {
    public enum Content: Hashable, Sendable {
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
    public let isExpiringVideo: Bool

    public init(
        content: Content,
        contentType: String,
        fileName: String?,
        byteCount: Int64,
        durationMs: Int64? = nil,
        viewOnce: Bool = false,
        ownsFile: Bool = false,
        isExpiringVideo: Bool = false
    ) {
        self.content = content
        self.contentType = contentType
        self.fileName = fileName
        self.byteCount = byteCount
        self.durationMs = durationMs
        self.viewOnce = viewOnce
        self.ownsFile = ownsFile
        self.isExpiringVideo = isExpiringVideo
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

    public func outgoingTextID(for _: String, linkPreview _: LinkPreviewDraft?) -> String? {
        nil
    }

    public func sendText(
        conversationID _: String,
        body _: String,
        quoteMessageID _: String?,
        linkPreview _: LinkPreviewDraft?,
        messageID _: String?
    ) async throws {}

    public func conversationViewed(conversationID _: String) async throws {}

    public func sendTyping(_: TypingAction, conversationID _: String) async throws {}

    public func resetSecureSession(conversationID _: String) async throws {}

    public func sendReaction(
        conversationID _: String,
        messageID _: String,
        emoji _: String,
        remove _: Bool
    ) async throws {}

    public func sendEdit(conversationID _: String, messageID _: String, body _: String) async throws {}

    public func sendPin(conversationID _: String, messageID _: String, unpin _: Bool) async throws {}

    public func acceptRequest(conversationID _: String) async throws {}

    public func block(conversationID _: String) async throws {}

    public func unblock(conversationID _: String) async throws {}

    public func report(conversationID _: String) async throws {}

    public func sendAttachment(conversationID _: String, draft _: AttachmentDraft) async throws {}

    public func fetchPendingAttachments(conversationID _: String) async {}

    public func setTimer(conversationID _: String, seconds _: Int) async throws {}

    public func startVoiceCall(conversationID _: String) async throws {}

    public func startVideoCall(conversationID _: String) async throws {}

    /// Never builds a card: nothing here may reach a linked site.
    public func linkPreviewsEnabled() async -> Bool {
        false
    }

    public func generateLinkPreview(conversationID _: String, url _: URL) async throws -> LinkPreviewDraft {
        throw LinkPreviewRefusal.disabled
    }

    public func setMuted(conversationID _: String, muted _: Bool) async throws {}

    public func setNickname(conversationID _: String, nickname _: String?) async throws {}

    public func setChatBackground(conversationID _: String, photoURL _: URL?) async throws {}

    public func setScreenshotRequirement(_: Bool, conversationID _: String) async throws {}
}
