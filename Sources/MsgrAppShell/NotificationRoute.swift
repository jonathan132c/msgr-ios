import Foundation
import Observation

/// Holds a notification tap until the authenticated, unlocked tabs can resolve it in the encrypted store.
/// Only the random local message UUID crosses into notification metadata; no body, key, ACI or phone number does.
@Observable
@MainActor
final class NotificationRoute {
    static let shared = NotificationRoute()
    nonisolated static let messageKey = "msgr.local-message-id"

    private(set) var pendingMessageID: String?

    func receive(messageID: String) {
        guard UUID(uuidString: messageID) != nil else { return }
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
    }
}
