import Foundation
import MsgrSettingsFeature
#if canImport(UIKit)
    import UIKit
#endif
#if os(iOS)
    import UserNotifications

    /// The system notification permission (MSGR-2.9-IOS): `UNUserNotificationCenter.notificationSettings()` for the
    /// status — read fresh every time, so the choice an account made on an earlier build is reported as it is — and
    /// `requestAuthorization([.alert, .sound])` for the prompt. It is never mocked in the UI test that proves the
    /// prompt.
    /// Nothing here logs.
    struct LiveNotificationAuthorizer: NotificationAuthorizing {
        func status() async -> NotificationAuthorization {
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: .notDetermined
            case .denied: .denied
            case .authorized: .authorized
            case .provisional: .provisional
            case .ephemeral: .ephemeral
            @unknown default: .denied
            }
        }

        func requestAlertSound() async -> Bool {
            await (try? UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }
    }
#endif

extension AppEnvironment {
    /// The system permission seam; nil where there is no notification center to ask (the macOS package build).
    static func makeNotificationAuthorizer() -> (any NotificationAuthorizing)? {
        #if os(iOS)
            LiveNotificationAuthorizer()
        #else
            nil
        #endif
    }

    /// Opens msgr's page in the Settings app (the only place a denied permission can be changed).
    @MainActor
    static func openSystemSettings() {
        #if canImport(UIKit)
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        #endif
    }

    /// The Notifications screen's model (MSGR-2.9-IOS) over the LIVE permission — also in a DEBUG UI-test launch, whose
    /// test accepts the real system prompt — and, on a grant, an APNs registration. "Show message text"
    /// (MSGR-4.10-IOS) saves through the shared preferences into the encrypted store's own column, which delivery reads
    /// on every notification. Nil without a notification center.
    @MainActor
    func makeNotificationSetup() -> NotificationSetupModel? {
        guard let authorizer = Self.makeNotificationAuthorizer() else { return nil }
        return NotificationSetupModel(
            authorizer: authorizer,
            previews: preferences,
            openSettings: { Self.openSystemSettings() },
            onAuthorized: {
                #if canImport(UIKit)
                    #if DEBUG
                        if UITestLaunchMode.isActive() {
                            return
                        }
                    #endif
                    UIApplication.shared.registerForRemoteNotifications()
                #endif
            }
        )
    }
}
