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
    public final class MsgrAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
        public func application(
            _ application: UIApplication,
            didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
        ) -> Bool {
            UNUserNotificationCenter.current().delegate = self
            AppSwitcherShield.install()
            #if DEBUG
                UITestSoftwareKeyboard.keepVisibleIfRequested()
                // A UI-test launch runs with UIKit animations off: XCTest waits for every animation to settle before
                // it acts, and no test asserts on motion. `ShellView` turns the SwiftUI half off the same way.
                if UITestLaunchMode.isActive() {
                    UIView.setAnimationsEnabled(false)
                }
            #endif
            if DeliveryHub.resolve() != nil {
                application.registerForRemoteNotifications()
            }
            // MSGR-8.5-IOS: CallKit + PushKit, at every launch (a VoIP push must always be reported); never in a
            // UI-test launch.
            CallKitSystem.install()
            return true
        }

        public nonisolated func userNotificationCenter(
            _: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse
        ) async {
            let userInfo = response.notification.request.content.userInfo
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                  let tap = MessageNotificationTap(userInfo: userInfo)
            else { return }
            await MainActor.run { NotificationRoute.shared.receive(tap) }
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

        public func application(
            _ application: UIApplication,
            didReceiveRemoteNotification userInfo: [AnyHashable: Any]
        ) async -> UIBackgroundFetchResult {
            // On a LOCKED phone the WhenUnlockedThisDeviceOnly Keychain is unreadable, so a cold launch resolves no
            // model and returns .noData; nothing is acked, and the next foreground drain delivers. The OS still
            // displays a generic remote alert without opening the database or reading any keys.
            guard let delivery = DeliveryHub.resolve() else { return .noData }
            let backgroundTask = BackgroundTask(application: application) { [weak delivery] in
                delivery?.stopPushDrain()
            }
            defer { backgroundTask.end() }
            do {
                return try await delivery.handlePush(
                    presentedRemotely: RemoteMessageAlert.isPresent(in: userInfo)
                ) ? .newData : .noData
            } catch {
                return .failed
            }
        }
    }

    /// UIKit's background-session completion handler, carried to the transport (UIKit calls it on the main queue,
    /// which is where the transport calls it back).
    private struct UncheckedCompletion: @unchecked Sendable {
        let run: () -> Void

        var call: @Sendable () -> Void {
            { run() }
        }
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
