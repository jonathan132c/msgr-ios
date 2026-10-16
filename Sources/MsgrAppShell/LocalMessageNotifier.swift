#if canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// The local new-message notification (MSGR-4.7-IOS; there is no Notification Service Extension in P0): the
    /// conversation's title and the literal "New message". The body never reaches a notification, and the server's
    /// push itself is content-free (`content-available`). Banners are grouped by conversation (`threadIdentifier` is
    /// the same title the banner already shows, nothing more). Asking for the permission is
    /// `LiveNotificationAuthorizer`'s (MSGR-2.9-IOS), which `DeliveryModel` and the Notifications screen share. Nothing
    /// here logs.
    struct LocalMessageNotifier: NewMessageNotifying {
        /// The notification's body, always: never the message text.
        static let body = "New message"

        static func content(title: String, messageID: String) -> UNMutableNotificationContent {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = Self.body
            content.sound = .default
            content.threadIdentifier = title
            content.userInfo = [NotificationRoute.messageKey: messageID]
            return content
        }

        func notify(title: String, messageID: String) async {
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: Self.content(title: title, messageID: messageID),
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
#endif
