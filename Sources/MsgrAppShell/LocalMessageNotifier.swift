#if canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// The local new-message notification (MSGR-4.7-IOS; there is no Notification Service Extension in P0): the
    /// conversation's title, and as the body either the message's text — only when `DeliveryModel` passes a `preview`,
    /// which it does only while "Show message text" is on and the app lock does not require authentication
    /// (MSGR-4.10-IOS) — or the literal "New message". The text comes from the row this device already decrypted; the
    /// relay's alert carries only generic text. Alert-triggered drains suppress a duplicate local banner.
    /// Silent wakes and background socket delivery still use this notifier. Banners are grouped by conversation
    /// (`threadIdentifier` is the same title the banner already shows, nothing more) and the tap routes by the opaque
    /// local message id alone. Asking for the permission is `LiveNotificationAuthorizer`'s (MSGR-2.9-IOS), which
    /// `DeliveryModel` and the Notifications screen share. Nothing here logs.
    struct LocalMessageNotifier: NewMessageNotifying {
        /// The generic body: what every notification shows unless a preview was allowed.
        static let body = "New message"

        /// `preview` (already gated and non-blank) becomes the body; nil keeps the generic `body`.
        static func content(title: String, preview: String?, messageID: String) -> UNMutableNotificationContent {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = preview ?? Self.body
            content.sound = .default
            content.threadIdentifier = title
            content.userInfo = [NotificationRoute.messageKey: messageID]
            return content
        }

        func notify(title: String, preview: String?, messageID: String) async {
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: Self.content(title: title, preview: preview, messageID: messageID),
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
#endif
