#if os(iOS)
    import Foundation
    import UserNotifications

    /// The local new-message notification (MSGR-4.7-IOS; there is no Notification Service Extension in P0): the
    /// conversation's title and the literal "New message". The body never reaches a notification, and the server's
    /// push itself is content-free (`content-available`). Banners are grouped by conversation (`threadIdentifier` is
    /// the same title the banner already shows, nothing more). Nothing here logs.
    struct LocalMessageNotifier: NewMessageNotifying {
        /// The notification's body, always: never the message text.
        static let body = "New message"

        func requestAuthorization() async {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }

        func notify(title: String) async {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = Self.body
            content.sound = .default
            content.threadIdentifier = title
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
#endif
