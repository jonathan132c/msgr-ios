#if canImport(UIKit)
    import Foundation
    import MsgrAPI
    import UIKit
    import UserNotifications

    /// The app delegate the thin `@main` entry adapts (`@UIApplicationDelegateAdaptor`), for the APNs callbacks SwiftUI
    /// has no scene-level hook for (MSGR-4.7-IOS). Every behaviour lives here, in the shell, behind `DeliveryHub`:
    /// - launch: a registered device asks for its APNs token;
    /// - a token (every launch and every change): `PUT /accounts/push`, idempotent on the server;
    /// - a content-available push (no alert): the pull path inside a background task, completing `.newData` /
    ///   `.noData`, or `.failed` when the drain could not finish. The drain is time-limited
    ///   (`DeliveryModel.pushDrainBudget`) and the background task's expiry stops it, so it returns inside the wake's
    ///   window with what it stored. Every path completes, so iOS keeps waking the app.
    /// - launch also installs the app-switcher shield (MSGR-4.8-IOS), unconditionally: it is always on, registered or
    ///   not, App lock or not, UI-test launch or not.
    /// - a relaunch for the attachment background session (MSGR-5.5-IOS) hands its completion handler to
    ///   `BackgroundAttachmentTransport`, which calls it once the session delivered its events.
    /// - launch installs CallKit and the PushKit VoIP registry (MSGR-8.5-IOS, `CallKitSystem`): the VoIP token is
    ///   registered like the APNs one, and a content-free VoIP push is reported to CallKit at once, then pulled.
    /// A UI-test launch has no `DeliveryModel`, so none of this reaches the network. Nothing here logs.
    public final class MsgrAppDelegate: NotificationTapDelegate, UIApplicationDelegate {
        public func application(
            _ application: UIApplication,
            didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
        ) -> Bool {
            UNUserNotificationCenter.current().delegate = self
            AppSwitcherShield.install()
            #if DEBUG
                UITestSoftwareKeyboard.keepVisibleIfRequested()
            #endif
            if DeliveryHub.resolve() != nil {
                application.registerForRemoteNotifications()
            }
            // MSGR-8.5-IOS: CallKit + PushKit, at every launch (a VoIP push must always be reported); never in a
            // UI-test launch.
            CallKitSystem.install()
            return true
        }

        // A tap on a banner, the extension's rewritten alert or the relay's generic alert (MSGR-4.25-IOS) reaches
        // `userNotificationCenter(_:didReceive:withCompletionHandler:)`, inherited unchanged from the UIKit-free
        // `NotificationTapDelegate` so `swift test` drives this exact method (NotificationTapResponderTests).

        /// What a notification tap asks for (`NotificationTapResponder.tap`): a default-action tap on a banner or a
        /// rewritten alert carrying a local message id, the relay's generic alert, or nil.
        nonisolated static func tap(
            userInfo: [AnyHashable: Any],
            actionIdentifier: String
        ) -> MessageNotificationTap? {
            NotificationTapResponder.tap(userInfo: userInfo, actionIdentifier: actionIdentifier)
        }

        /// Hands a tap to `NotificationRoute`, which holds it until the unlocked tabs open its conversation.
        @MainActor static func open(_ tap: MessageNotificationTap) {
            NotificationRoute.shared.receive(tap)
        }

        public func application(
            _: UIApplication,
            didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
        ) {
            DeliveryHub.resolve()?.registerPushToken(deviceToken)
        }

        public func application(
            _: UIApplication,
            handleEventsForBackgroundURLSession identifier: String,
            completionHandler: @escaping () -> Void
        ) {
            let completion = UncheckedCompletion(run: completionHandler)
            guard BackgroundAttachmentTransport.shared.handleEvents(identifier: identifier, completion: completion.call)
            else {
                completionHandler()
                return
            }
        }

        public func application(_: UIApplication, didFailToRegisterForRemoteNotificationsWithError _: any Error) {
            // No token (simulator, no entitlement, offline): the socket and the foreground drain still deliver.
        }

        /// A content-available push. The completion-handler form, never `async` (MSGR-4.25-IOS): an async witness
        /// would complete UIKit's handler on a cooperative thread. The payload is parsed here, on UIKit's main-thread
        /// call, and the drain runs in a main-actor task that completes the handler on the main thread.
        public func application(
            _ application: UIApplication,
            didReceiveRemoteNotification userInfo: [AnyHashable: Any],
            fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
        ) {
            let presentedRemotely = RemoteMessageAlert.isPresent(in: userInfo)
            let completion = UncheckedFetchCompletion(run: completionHandler)
            Task { @MainActor in
                await completion.run(Self.drainPush(application: application, presentedRemotely: presentedRemotely))
            }
        }

        /// The push's pull path inside a background task, mapped to `.newData` / `.noData` / `.failed`.
        @MainActor
        private static func drainPush(
            application: UIApplication,
            presentedRemotely: Bool
        ) async -> UIBackgroundFetchResult {
            // When the Keychain cannot be read (a phone not unlocked since boot, or items still WhenUnlocked before
            // their MSGR-4.21-IOS migration) a cold launch resolves no model and returns .noData; nothing is acked,
            // and the next foreground drain delivers. MSGR-4.21-IOS: an alert push is rewritten by the Notification
            // Service Extension when it can; when its drain fails the OS shows the relay's generic alert unchanged.
            // MSGR-4.24-IOS: when THIS drain stores the push's message first, the extension finds nothing new and
            // shows nothing (no sound either), so the banner this drain posts is that message's one notification.
            guard let delivery = DeliveryHub.resolve() else { return .noData }
            let backgroundTask = BackgroundTask(application: application) { [weak delivery] in
                delivery?.stopPushDrain()
            }
            defer { backgroundTask.end() }
            do {
                return try await delivery.handlePush(presentedRemotely: presentedRemotely) ? .newData : .noData
            } catch {
                return .failed
            }
        }
    }

    /// UIKit's fetch completion handler, called back by the main-actor drain (UIKit asks for the main thread).
    private struct UncheckedFetchCompletion: @unchecked Sendable {
        let run: (UIBackgroundFetchResult) -> Void
    }

    /// One `beginBackgroundTask` / `endBackgroundTask` pair, ended exactly once (by the caller or by expiry); on
    /// expiry `onExpiry` runs first, to stop the work the task covers.
    @MainActor
    private final class BackgroundTask {
        private let application: UIApplication
        private var identifier: UIBackgroundTaskIdentifier = .invalid

        init(application: UIApplication, onExpiry: @escaping @MainActor () -> Void) {
            self.application = application
            identifier = application.beginBackgroundTask(withName: "msgr.delivery.push") { [weak self] in
                MainActor.assumeIsolated {
                    onExpiry()
                    self?.end()
                }
            }
        }

        func end() {
            guard identifier != .invalid else { return }
            application.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }
#endif
