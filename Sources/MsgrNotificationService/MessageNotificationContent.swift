#if canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// The one builder of a message notification's visible content (MSGR-4.21-IOS), used by the app's local banner
    /// (`LocalMessageNotifier`) and by the extension's rewrite of the relay's alert: the conversation's title, the
    /// gated text or the generic "New message", grouped by conversation (`threadIdentifier` is the same title the
    /// banner shows, nothing more) and routed by the local message id alone.
    public enum MessageNotificationContent {
        /// Writes title, body, thread and route into `content`; `preview` must already be gated (nil = generic body).
        /// The sound (and anything else) is the caller's.
        public static func apply(
            to content: UNMutableNotificationContent,
            title: String,
            preview: String?,
            messageID: String
        ) {
            content.title = title
            content.subtitle = ""
            content.body = preview ?? NotificationPayload.genericBody
            content.threadIdentifier = title
            content.userInfo = NotificationPayload.userInfo(messageID: messageID)
        }

        /// MSGR-33.10-IOS: the content of a LOCKED chat's message (its screenshot requirement applies while this device
        /// allows screenshots): no title, no subtitle, the generic "New message", a fixed thread that names no
        /// conversation, and the tap route — never a sender, a name or any text.
        public static func applyLocked(to content: UNMutableNotificationContent, messageID: String) {
            content.title = NotificationPayload.lockedTitle
            content.subtitle = ""
            content.body = NotificationPayload.genericBody
            content.threadIdentifier = NotificationPayload.lockedThread
            content.userInfo = NotificationPayload.userInfo(messageID: messageID)
        }
    }
#endif
