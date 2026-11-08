#if DEBUG && canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// DEBUG builds only (MSGR-4.25-IOS): builds the `UNNotificationResponse` the system hands the app delegate's tap
    /// callback, so a test — and the DEBUG `UITestNotificationTap` seam — can drive that callback with a real payload.
    /// UserNotifications has no public initialiser for a response or a notification, so each is a subclass decoded
    /// from an empty keyed coder whose `request` / `notification` / `actionIdentifier` are overridden. The request is
    /// a real `UNNotificationRequest` over the caller's content. A nil result means the coder trick failed on this SDK;
    /// every consumer must fail loudly on it, never skip.
    enum NotificationResponseFixture {
        /// A response to the notification whose content's `userInfo` is `userInfo`, answered with `actionIdentifier`.
        static func response(
            userInfo: [AnyHashable: Any],
            actionIdentifier: String = UNNotificationDefaultActionIdentifier
        ) -> UNNotificationResponse? {
            let content = UNMutableNotificationContent()
            content.userInfo = userInfo
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            guard let notification = FixtureNotification(request: request) else { return nil }
            return FixtureResponse(notification: notification, actionIdentifier: actionIdentifier)
        }
    }

    /// A notification carrying a fixed request.
    private final class FixtureNotification: UNNotification {
        private let fixtureRequest: UNNotificationRequest

        init?(request: UNNotificationRequest) {
            fixtureRequest = request
            super.init(coder: EmptyKeyedCoder())
        }

        required init?(coder _: NSCoder) {
            nil
        }

        override var request: UNNotificationRequest {
            fixtureRequest
        }

        override var date: Date {
            Date()
        }
    }

    /// A response carrying a fixed notification and action.
    private final class FixtureResponse: UNNotificationResponse {
        private let fixtureNotification: UNNotification
        private let fixtureActionIdentifier: String

        init?(notification: UNNotification, actionIdentifier: String) {
            fixtureNotification = notification
            fixtureActionIdentifier = actionIdentifier
            super.init(coder: EmptyKeyedCoder())
        }

        required init?(coder _: NSCoder) {
            nil
        }

        override var notification: UNNotification {
            fixtureNotification
        }

        override var actionIdentifier: String {
            fixtureActionIdentifier
        }
    }

    /// A keyed coder that holds nothing: every object decodes as nil and every scalar as zero.
    private final class EmptyKeyedCoder: NSCoder {
        override var allowsKeyedCoding: Bool {
            true
        }

        override var requiresSecureCoding: Bool {
            false
        }

        override func containsValue(forKey _: String) -> Bool {
            false
        }

        override func decodeObject(forKey _: String) -> Any? {
            nil
        }

        override func decodeBool(forKey _: String) -> Bool {
            false
        }

        override func decodeInt32(forKey _: String) -> Int32 {
            0
        }

        override func decodeInt64(forKey _: String) -> Int64 {
            0
        }

        override func decodeInteger(forKey _: String) -> Int {
            0
        }

        override func decodeDouble(forKey _: String) -> Double {
            0
        }

        override func decodeFloat(forKey _: String) -> Float {
            0
        }
    }
#endif
