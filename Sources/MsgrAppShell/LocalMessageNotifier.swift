#if canImport(UserNotifications)
    import Foundation
    import MsgrNotificationService
    import UserNotifications

    /// The local new-message notification (MSGR-4.7-IOS): the conversation's title, and as the body either
    /// the message's text — only when `DeliveryModel` passes a `preview`, which it does only while "Show
    /// message text" is on and the app lock does not require authentication (MSGR-4.10-IOS) — or the literal
    /// "New message". The text comes from the row this device already decrypted; the relay's alert carries
    /// only generic text. MSGR-4.27-IOS: alert-triggered drains post no local banner; the Notification Service
    /// Extension rewrites the push for the message whichever process stored it first. This app-side banner remains
    /// for silent wakes, legacy-token fallback and background socket delivery, and is never posted for a message
    /// the extension already announced. The app marks its banners in the same shared notification set.
    /// Both build their content with the ONE `MessageNotificationContent` builder.
    /// Banners are grouped by conversation (`threadIdentifier` is the same title the banner already shows, nothing
    /// more) and the tap routes by the opaque local message id alone. Asking for the permission is
    /// `LiveNotificationAuthorizer`'s (MSGR-2.9-IOS), which `DeliveryModel` and the Notifications screen share. Nothing
    /// here logs.
    struct LocalMessageNotifier: NewMessageNotifying {
        /// The generic body: what every notification shows unless a preview was allowed.
        static let body = NotificationPayload.genericBody

        /// `preview` (already gated and non-blank) becomes the body; nil keeps the generic `body`. A sounding banner
        /// plays the supplied `notification.wav` (`MessageNotificationSound`, MSGR-20.7-IOS); `silent` drops the sound
        /// entirely. MSGR-4.27-IOS: the app's delivery requests sounding banners only; alert wakes use the extension.
        static func content(
            title: String,
            preview: String?,
            messageID: String,
            silent: Bool
        ) -> UNMutableNotificationContent {
            let content = UNMutableNotificationContent()
            if title == NotificationPayload.lockedTitle {
                // MSGR-33.10-IOS: the empty title marks a locked chat (a real title is never empty:
                // `NotificationPayload.title(from:)`): no name, no text, a fixed thread.
                MessageNotificationContent.applyLocked(to: content, messageID: messageID)
            } else {
                MessageNotificationContent.apply(to: content, title: title, preview: preview, messageID: messageID)
            }
            content.sound = silent ? nil : MessageNotificationSound.sound
            return content
        }

        /// A stable local identifier lets expiry withdraw an add whose completion callback has not returned yet.
        static func request(title: String, preview: String?, messageID: String, silent: Bool) -> UNNotificationRequest {
            UNNotificationRequest(
                identifier: DeliveredBanner.appRequestIdentifier(messageID: messageID),
                content: content(title: title, preview: preview, messageID: messageID, silent: silent),
                trigger: nil
            )
        }

        @discardableResult
        func notify(title: String, preview: String?, messageID: String, silent: Bool) async -> Bool {
            do {
                try await UNUserNotificationCenter.current().add(Self.request(
                    title: title, preview: preview, messageID: messageID, silent: silent
                ))
                return true
            } catch {
                // MSGR-4.27-IOS: no notification was accepted, so the shared announcement mark must stay unset.
                return false
            }
        }

        func withdraw(messageID: String) {
            NotificationCenterAppBanners().discardAppBanner(messageID: messageID)
        }
    }
#endif
