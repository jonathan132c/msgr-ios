#if canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// The whole body of the app delegate's notification-tap callback (MSGR-4.25-IOS), kept free of UIKit so
    /// `swift test` on macOS drives the same code the system callback runs.
    ///
    /// Invariant: the completion handler UIKit passes is called ON THE MAIN THREAD, after the tap was handed to
    /// `NotificationRoute.shared`. UIKit runs its state-restoration snapshot inside that completion and aborts the
    /// process when it fires anywhere else — which is what the former `nonisolated func userNotificationCenter(_:
    /// didReceive:) async` did on every tap: Swift returned the async method, and so called UIKit's completion, on a
    /// cooperative thread. The payload is parsed on the calling thread (the dictionary is not Sendable); only the
    /// parsed `MessageNotificationTap` crosses to the main thread.
    enum NotificationTapResponder {
        /// What a notification tap asks for: a default-action tap on a banner or a rewritten alert carrying a local
        /// message id (`MessageNotificationTap.message`), the relay's generic alert (`.inbox`), or nil (another action,
        /// or a payload that names nothing).
        static func tap(
            userInfo: [AnyHashable: Any],
            actionIdentifier: String
        ) -> MessageNotificationTap? {
            guard actionIdentifier == UNNotificationDefaultActionIdentifier else { return nil }
            return MessageNotificationTap(userInfo: userInfo)
        }

        /// Parses `response`, then — on the main thread — hands the tap (if any) to `NotificationRoute.shared` and
        /// calls `completion`. Called on the main thread (UIKit's case) both run synchronously before this returns;
        /// called on any other thread they run on the main queue, so the completion never fires off the main thread.
        static func respond(
            to response: UNNotificationResponse,
            completion: @escaping @Sendable () -> Void
        ) {
            let parsed = Self.tap(
                userInfo: response.notification.request.content.userInfo,
                actionIdentifier: response.actionIdentifier
            )
            let finish: @MainActor @Sendable () -> Void = {
                if let tap = parsed {
                    NotificationRoute.shared.receive(tap)
                }
                completion()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(finish)
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated(finish)
                }
            }
        }
    }

    /// The notification-center delegate half of the app delegate (MSGR-4.25-IOS): `MsgrAppDelegate` SUBCLASSES this,
    /// so the `userNotificationCenter(_:didReceive:withCompletionHandler:)` below is the very method iOS calls on a
    /// tap — declared once, here, without UIKit, so `swift test` on macOS invokes the production callback itself
    /// (through the `UNUserNotificationCenterDelegate` requirement, as the system does) rather than a stand-in.
    ///
    /// The completion-handler form, NOT `async`: an async witness returns — and so calls UIKit's completion, inside
    /// which UIKit snapshots for state restoration and asserts the main thread — on a cooperative thread, which aborted
    /// the app on every tap. `NotificationTapResponder` parses the payload, hands the tap to `NotificationRoute.shared`
    /// and calls the completion on the main thread. The DEBUG `UITestNotificationTap` seam enters here too.
    @MainActor
    public class NotificationTapDelegate: NSObject, UNUserNotificationCenterDelegate {
        public nonisolated func userNotificationCenter(
            _: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            NotificationTapResponder.respond(to: response, completion: UncheckedCompletion(run: completionHandler).call)
        }
    }

    /// A completion handler handed over by Objective-C (UIKit calls it on the main queue, which is where msgr calls it
    /// back), carried as `@Sendable` to the code that completes it.
    struct UncheckedCompletion: @unchecked Sendable {
        let run: () -> Void

        var call: @Sendable () -> Void {
            { run() }
        }
    }
#endif
