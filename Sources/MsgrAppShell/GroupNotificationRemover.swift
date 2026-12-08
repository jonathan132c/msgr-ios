import Foundation
import MsgrNotificationService
import MsgrProtocol
#if canImport(UserNotifications)
    import UserNotifications
#endif

/// The notification center as a wiped group's notification removal reads and writes it (MSGR-33.15-IOS), so the
/// removal is testable without `UNUserNotificationCenter` (which a headless `swift test` cannot observe).
protocol GroupNotificationCenter: Sendable {
    /// Every delivered notification, as the replacement decision already reads them.
    func deliveredNotifications() async -> [DeliveredBanner]
    func removeDelivered(identifiers: [String])
    func removePending(identifiers: [String])
}

/// Removes a wiped group's delivered and pending notifications (MSGR-33.15-IOS, MsgrProtocol's
/// `GroupNotificationCancelling` seam): the app's own banners by their stable request identifier
/// (`DeliveredBanner.appRequestIdentifier`, pending AND delivered), and every delivered notification — the
/// extension's push rewrites included — whose tap route (`NotificationPayload.localMessageIDKey`) is one of the wiped
/// messages. Identifiers and message ids only; nothing here logs.
struct GroupNotificationRemover: GroupNotificationCancelling {
    let center: any GroupNotificationCenter

    func cancelNotifications(messageIDs: [String]) async {
        guard !messageIDs.isEmpty else { return }
        let identifiers = await Self.identifiers(messageIDs: messageIDs, delivered: center.deliveredNotifications())
        center.removePending(identifiers: identifiers.pending)
        center.removeDelivered(identifiers: identifiers.delivered)
    }

    /// The pending and delivered identifiers to remove for `messageIDs`, each once, in a stable order.
    static func identifiers(
        messageIDs: [String],
        delivered: [DeliveredBanner]
    ) -> (pending: [String], delivered: [String]) {
        let wiped = Set(messageIDs.map { $0.lowercased() })
        let pending = messageIDs.map(DeliveredBanner.appRequestIdentifier(messageID:))
        var seen = Set(pending)
        let routed = delivered
            .filter { $0.messageID.map { wiped.contains($0.lowercased()) } ?? false }
            .map(\.identifier)
            .filter { seen.insert($0).inserted }
        return (pending, pending + routed)
    }
}

#if canImport(UserNotifications)
    /// The live center: the app's `UNUserNotificationCenter`.
    struct LiveGroupNotificationCenter: GroupNotificationCenter {
        func deliveredNotifications() async -> [DeliveredBanner] {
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

        func removeDelivered(identifiers: [String]) {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        }

        func removePending(identifiers: [String]) {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        }
    }
#endif

extension GroupNotificationRemover {
    /// The production remover: the live center where UserNotifications exists, else nothing to cancel.
    static func live() -> any GroupNotificationCancelling {
        #if canImport(UserNotifications)
            GroupNotificationRemover(center: LiveGroupNotificationCenter())
        #else
            NoGroupNotifications()
        #endif
    }
}
