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
actor LiveConversationMessaging: ConversationMessaging {
    private struct Parts {
        let messages: MessageStore
        let sender: MessageSender
        let receipts: ReadReceiptCoordinator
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
        let parts = try resolve()
        let aci = try parts.messages.recipientAci(conversationID: conversationID)
        try await parts.sender.sendTyping(action, to: aci)
    }

    func resetSecureSession(conversationID: String) async throws {
        try await resolve().sender.resetSecureSession(conversationID: conversationID)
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
        let sender = MessageSender(
            store: MsgrSignalProtocolStore(database: opened, keychain: keychain),
            messages: messages,
            client: MsgrClient(baseURL: baseURL, credential: credential),
            preferences: preferences
        )
        let built = Parts(
            messages: messages,
            sender: sender,
            receipts: ReadReceiptCoordinator(messages: messages, sender: sender)
        )
        parts = built
        return built
    }
}
