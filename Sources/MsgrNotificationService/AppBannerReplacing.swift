import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif

/// MSGR-4.27-IOS: the APP's own new-message banners still on screen, as the Notification Service Extension sees them.
///
/// The one case where an alert push finds no message left to announce yet still names a real message is the app having
/// bannered it first (a backgrounded socket or a silent wake, both of which mark it in `extension_notified`). Handing
/// that push back as an empty content is NOT reliably suppressed without the Notification Filtering entitlement — a
/// device may still display the relay's generic, toggle-ignoring alert beside the app's banner, the duplicate. So the
/// extension instead REPLACES the app's banner: it removes it and presents the same message once, through the same
/// preview gate, without a second sound (`ExtensionOutcome.replaceAppBanner`).
///
/// Invariants: only a LOCAL banner (no push trigger) is ever named or removed — the extension's own rewrites and the
/// relay's alerts are never touched; a banner is identified only by its `NotificationPayload.localMessageIDKey`;
/// nothing here logs.
public protocol AppBannerReplacing: Sendable {
    /// The local message ids of the app's own banners still on screen, newest first, each once.
    func deliveredAppBannerMessageIDs() async -> [String]
    /// Removes every app banner still on screen routed to `messageID` (never a push-triggered notification).
    func removeAppBanners(messageID: String) async
    /// Expiry cannot wait for a notification-center lookup. Withdraw the app's known request, pending or delivered,
    /// by its stable LOCAL identifier, without any callback. A late app post also withdraws itself after completion.
    func discardAppBanner(messageID: String)
}

/// One delivered notification as the replacement decision reads it.
public struct DeliveredBanner: Equatable, Sendable {
    /// Only app-created requests use this namespace. A remote request's identifier is never used for withdrawal.
    public static func appRequestIdentifier(messageID: String) -> String {
        "msgr.message.\(messageID.lowercased())"
    }

    public let identifier: String
    public let date: Date
    /// True for a remote push's notification (the relay's alert or the extension's rewrite of one).
    public let fromPush: Bool
    /// Its tap route, when it has one.
    public let messageID: String?

    public init(identifier: String, date: Date, fromPush: Bool, messageID: String?) {
        self.identifier = identifier
        self.date = date
        self.fromPush = fromPush
        self.messageID = messageID
    }

    /// The app's own banners' message ids, newest first, each once: push-triggered and unrouted ones are left out.
    public static func appBannerMessageIDs(in delivered: [DeliveredBanner]) -> [String] {
        var seen = Set<String>()
        return delivered
            .filter { !$0.fromPush }
            .sorted { $0.date > $1.date }
            .compactMap(\.messageID)
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// The identifiers of the app's own banners routed to `messageID` (never a push-triggered one).
    public static func appBannerIdentifiers(in delivered: [DeliveredBanner], messageID: String) -> [String] {
        delivered
            .filter { !$0.fromPush && $0.messageID?.lowercased() == messageID.lowercased() }
            .map(\.identifier)
    }
}

/// No banners on screen: a test environment without a notification center.
public struct NoAppBanners: AppBannerReplacing {
    public init() {}
    public func deliveredAppBannerMessageIDs() async -> [String] {
        []
    }

    public func removeAppBanners(messageID _: String) async {}
    public func discardAppBanner(messageID _: String) {}
}

#if canImport(UserNotifications)
    /// The real extension's view of the app's banners: `UNUserNotificationCenter`'s delivered notifications (the
    /// extension shares the app's notification center), a banner without a `UNPushNotificationTrigger` being the app's.
    public struct NotificationCenterAppBanners: AppBannerReplacing {
        public init() {}

        public func deliveredAppBannerMessageIDs() async -> [String] {
            await DeliveredBanner.appBannerMessageIDs(in: Self.delivered())
        }

        public func removeAppBanners(messageID: String) async {
            let identifiers = await DeliveredBanner.appBannerIdentifiers(in: Self.delivered(), messageID: messageID)
            guard !identifiers.isEmpty else { return }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        }

        public func discardAppBanner(messageID: String) {
            let identifiers = [DeliveredBanner.appRequestIdentifier(messageID: messageID)]
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }

        private static func delivered() async -> [DeliveredBanner] {
            await withCheckedContinuation { continuation in
                UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                    continuation.resume(returning: notifications.map { notification in
                        DeliveredBanner(
                            identifier: notification.request.identifier,
                            date: notification.date,
                            fromPush: notification.request.trigger is UNPushNotificationTrigger,
                            messageID: notification.request.content
                                .userInfo[NotificationPayload.localMessageIDKey] as? String
                        )
                    })
                }
            }
        }
    }
#endif
