#if canImport(UserNotifications)
    import Foundation
    import MsgrNotificationService
    import UserNotifications

    /// The local new-message notification (MSGR-4.7-IOS): the conversation's title, and as the body either
    /// the message's text — only when `DeliveryModel` passes a `preview`, which it does only while "Show
    /// message text" is on and the app lock does not require authentication (MSGR-4.10-IOS) — or the literal
    /// "New message". The text comes from the row this device already decrypted; the relay's alert carries
    /// only generic text. During an alert-triggered drain (MSGR-4.20-IOS) a banner is posted only when a
    /// preview is allowed, without a sound (`silent`), beside the relay's generic alert, never removed.
    /// MSGR-4.21-IOS: the Notification Service Extension rewrites that alert itself when it can; this
    /// app-side banner remains for silent wakes, background socket delivery and an alert push the app drained
    /// first, and is never posted for a message the extension already announced. Both build their content
    /// with the ONE `MessageNotificationContent` builder.
    /// Banners are grouped by conversation (`threadIdentifier` is the same title the banner already shows, nothing
    /// more) and the tap routes by the opaque local message id alone. Asking for the permission is
    /// `LiveNotificationAuthorizer`'s (MSGR-2.9-IOS), which `DeliveryModel` and the Notifications screen share. Nothing
    /// here logs.
    struct LocalMessageNotifier: NewMessageNotifying {
        /// The generic body: what every notification shows unless a preview was allowed.
        static let body = NotificationPayload.genericBody

        /// `preview` (already gated and non-blank) becomes the body; nil keeps the generic `body`. `silent` drops the
        /// sound: the relay's alert for the same push already played one.
        static func content(
            title: String,
            preview: String?,
            messageID: String,
            silent: Bool
        ) -> UNMutableNotificationContent {
            let content = UNMutableNotificationContent()
            MessageNotificationContent.apply(to: content, title: title, preview: preview, messageID: messageID)
            content.sound = silent ? nil : .default
            return content
        }

        func notify(title: String, preview: String?, messageID: String, silent: Bool) async {
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: Self.content(title: title, preview: preview, messageID: messageID, silent: silent),
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
#endif
