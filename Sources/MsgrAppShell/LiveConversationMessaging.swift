import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrStorage

/// The conversation screen's messaging over the real pipeline: MsgrProtocol's `MessageSender` and
/// `ReadReceiptCoordinator` on the shared encrypted database, an authenticated `MsgrClient` for this device's
/// credential, and the persisted privacy preferences (`preferences`, the shell's `PrivacyPreferencesCache` reader —
/// deliberately no default, so every caller must wire the stored choice, MSGR-4.8-IOS).
///
/// Built lazily, on the first call, so opening the screen never opens the database or touches the network by itself; a
/// failure to open is thrown to the caller and retried on the next call. An actor, so the parts are built once. Nothing
/// here logs, and no error it throws carries a body or an aci.
///
/// MSGR-5.7-IOS: reactions, edits and pins go through `MessageSender`; Accept, Block, Unblock and Report through
/// MsgrProtocol's `ConversationRequestActions` over the same authenticated client (Report sends only the block `PUT`;
/// the rest stays on the device). Typing goes through the conversation-gated `sendTyping`, so nothing reaches a pending
/// request or a blocked peer. The screen never passes an aci: every peer is resolved here from the conversation id.
actor LiveConversationMessaging: ConversationMessaging {
    private struct Parts {
        let messages: MessageStore
        let sender: MessageSender
        let receipts: ReadReceiptCoordinator
        let requests: ConversationRequestActions
    }

    private let database: LaunchDatabase
    private let keychain: any KeychainStoring
    private let baseURL: URL
    private let credential: DeviceCredential
    private let preferences: @Sendable () -> PrivacyPreferences
    private var parts: Parts?

    init(
        database: LaunchDatabase,
        keychain: any KeychainStoring,
        baseURL: URL,
        credential: DeviceCredential,
        preferences: @escaping @Sendable () -> PrivacyPreferences
    ) {
        self.database = database
        self.keychain = keychain
        self.baseURL = baseURL
        self.credential = credential
        self.preferences = preferences
    }

    func sendText(conversationID: String, body: String, quoteMessageID: String?) async throws {
        try await resolve().sender.sendText(conversationID: conversationID, body: body, quoteMessageID: quoteMessageID)
    }

    func conversationViewed(conversationID: String) async throws {
        try await resolve().receipts.conversationViewed(conversationID: conversationID)
    }

    func sendTyping(_ action: TypingAction, conversationID: String) async throws {
        try await resolve().sender.sendTyping(action, conversationID: conversationID)
    }

    func resetSecureSession(conversationID: String) async throws {
        try await resolve().sender.resetSecureSession(conversationID: conversationID)
    }

    func sendReaction(conversationID: String, messageID: String, emoji: String, remove: Bool) async throws {
        try await resolve().sender.sendReaction(
            conversationID: conversationID,
            messageID: messageID,
            emoji: emoji,
            remove: remove
        )
    }

    func sendEdit(conversationID: String, messageID: String, body: String) async throws {
        try await resolve().sender.sendEdit(conversationID: conversationID, messageID: messageID, body: body)
    }

    func sendPin(conversationID: String, messageID: String, unpin: Bool) async throws {
        try await resolve().sender.sendPin(conversationID: conversationID, messageID: messageID, unpin: unpin)
    }

    func acceptRequest(conversationID: String) async throws {
        try await resolve().requests.accept(conversationID: conversationID)
    }

    func block(conversationID: String) async throws {
        try await resolve().requests.block(conversationID: conversationID)
    }

    func unblock(conversationID: String) async throws {
        try await resolve().requests.unblock(conversationID: conversationID)
    }

    func report(conversationID: String) async throws {
        try await resolve().requests.report(conversationID: conversationID)
    }

    func setTimer(conversationID: String, seconds: Int) async throws {
        try await resolve().sender.sendTimerUpdate(conversationID: conversationID, seconds: seconds)
    }

    private func resolve() throws -> Parts {
        if let parts {
            return parts
        }
        let opened = try database.database()
        let messages = MessageStore(database: opened)
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        let sender = MessageSender(
            store: MsgrSignalProtocolStore(database: opened, keychain: keychain),
            messages: messages,
            client: client,
            preferences: preferences
        )
        let built = Parts(
            messages: messages,
            sender: sender,
            receipts: ReadReceiptCoordinator(messages: messages, sender: sender),
            requests: ConversationRequestActions(
                client: client,
                messages: messages,
                conversations: ConversationStore(database: opened),
                sender: sender
            )
        )
        parts = built
        return built
    }
}
