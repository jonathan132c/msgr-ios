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
    /// Disappearing messages (MSGR-5.3-IOS): set the conversation's timer to `seconds` (0 = Off), store the
    /// "You set disappearing messages to …" row and tell the peer (a `timerUpdate` document).
    func setTimer(conversationID: String, seconds: Int) async throws
}

public extension ConversationMessaging {
    func conversationOpened(conversationID _: String) async {}
}

/// Messaging that does nothing: previews, the UI-test launch (which must never reach a server), and a shell without a
/// registered device.
public struct NoopConversationMessaging: ConversationMessaging {
    public init() {}

    public func sendText(conversationID _: String, body _: String, quoteMessageID _: String?) async throws {}

    public func conversationViewed(conversationID _: String) async throws {}

    public func sendTyping(_: TypingAction, conversationID _: String) async throws {}

    public func resetSecureSession(conversationID _: String) async throws {}

    public func setTimer(conversationID _: String, seconds _: Int) async throws {}
}
