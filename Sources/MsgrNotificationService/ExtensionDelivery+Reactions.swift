import Foundation
import MsgrStorage

/// MSGR-19.5-IOS: the extension's half of reaction notifications.
extension ExtensionDelivery {
    /// The newest reaction still owed a notification that this device received within the lookback (`since`,
    /// ms-epoch), rewritten as the reactor's name over "<name> liked / disliked / loves / reacted to your message" (by
    /// its emoji) — composed here, after the reaction was decrypted and committed, from the store alone; the push
    /// stays content-free. The tap routes by the reacted message's local id (its conversation opens). It is marked
    /// announced under the caller's notification lock, so the app never repeats it. Nil when none is owed; `.failed`
    /// (the original alert) when the store cannot be read or the mark cannot be written.
    static func announceOwedReaction(messages: MessageStore, since: Int64) -> ExtensionOutcome? {
        let owed: ReactionNotice?
        let notification: ReactionNotification?
        do {
            owed = try messages.newestOwedReaction(receivedSince: since)
            if let owed {
                notification = try messages.reactionNotification(for: owed)
            } else {
                notification = nil
            }
        } catch {
            return .failed
        }
        guard let owed, let notification, !notification.alreadyNotified else { return nil }
        guard (try? messages.markReactionNotified(owed)) != nil else { return .failed }
        let copy = NotificationPayload.reactionCopy(for: notification)
        return .rewrite(NotificationRewrite(
            title: copy.title, preview: copy.body, messageID: owed.messageID, reason: NotificationBodyReason(.reaction)
        ))
    }
}
