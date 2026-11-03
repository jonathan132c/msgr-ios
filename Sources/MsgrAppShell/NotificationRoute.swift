import Foundation
import MsgrNotificationService
import Observation

/// Holds a notification tap until the authenticated, unlocked tabs can resolve it in the encrypted store.
/// Only the random local message UUID crosses into notification metadata; no body, key, ACI or phone number does.
@Observable
@MainActor
final class NotificationRoute {
    static let shared = NotificationRoute()
    /// The key the app's banners and the Notification Service Extension's rewrites both carry (MSGR-4.21-IOS).
    nonisolated static let messageKey = NotificationPayload.localMessageIDKey

    private(set) var pendingMessageID: String?
    private(set) var pendingInboxRequest: UUID?

    /// A generic remote alert opens Chats after unlock; it cannot name a conversation from encrypted content.
    func receive(_ tap: MessageNotificationTap) {
        switch tap {
        case let .message(messageID):
            receive(messageID: messageID)
        case .inbox:
            pendingMessageID = nil
            pendingInboxRequest = UUID()
        }
    }

    /// Consumed only by the authenticated, unlocked tab view, without touching protected storage.
    func consumeInboxRequest() -> Bool {
        guard pendingInboxRequest != nil else { return false }
        pendingInboxRequest = nil
        return true
    }

    func receive(messageID: String) {
        guard UUID(uuidString: messageID) != nil else { return }
        pendingInboxRequest = nil
        pendingMessageID = messageID.lowercased()
    }

    /// Called only by the unlocked tab view. Cancellation (for example, the app locking) preserves the tap.
    func resolve(using lookup: @escaping @Sendable (String) throws -> String?) async -> String? {
        guard let messageID = pendingMessageID else { return nil }
        do {
            let conversation = try await Task.detached { try lookup(messageID) }.value
            guard !Task.isCancelled, pendingMessageID == messageID else { return nil }
            pendingMessageID = nil
            return conversation
        } catch {
            return nil
        }
    }

    func clear() {
        pendingMessageID = nil
        pendingInboxRequest = nil
    }
}
