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
    /// Stores and sends `body` (quoting `quoteMessageID` when given) to the conversation's peer.
    func sendText(conversationID: String, body: String, quoteMessageID: String?) async throws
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
    /// Disappearing messages (MSGR-5.3-IOS): set the conversation's timer to `seconds` (0 = Off), store the
    /// "You set disappearing messages to …" row and tell the peer (a `timerUpdate` document).
    func setTimer(conversationID: String, seconds: Int) async throws
}

/// Messaging that does nothing: previews, the UI-test launch (which must never reach a server), and a shell without a
/// registered device.
public struct NoopConversationMessaging: ConversationMessaging {
    public init() {}

    public func sendText(conversationID _: String, body _: String, quoteMessageID _: String?) async throws {}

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

    public func setTimer(conversationID _: String, seconds _: Int) async throws {}
}
