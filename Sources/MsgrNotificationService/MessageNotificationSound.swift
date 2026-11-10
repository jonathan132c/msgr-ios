#if canImport(UserNotifications)
    import Foundation
    import UserNotifications

    /// The ONE sound a sounding message notification plays (MSGR-20.7-IOS): the supplied `notification.wav`, shared by
    /// the app's own banner (`LocalMessageNotifier`) and the alert the Notification Service Extension rewrites
    /// (`NotificationServiceCore`).
    ///
    /// Invariants:
    /// - It is named, never `.default`: `UNNotificationSound(named:)` with exactly `fileName`.
    /// - iOS resolves the name against the MAIN app bundle — also for an alert the extension rewrites — so the file is
    ///   committed under App/Sounds/ and bundled at Msgr.app's root (pinned by the app-hosted `BundledSoundTests`);
    ///   nothing is bundled into the extension.
    /// - A silent notification carries no sound at all; that decision is the caller's, never this namespace's.
    /// - Nothing here logs (SwiftLint `no_logging_in_notification_service`).
    public enum MessageNotificationSound {
        /// The bundled file's name, extension included (docs/third-party.md records its provenance).
        public static let fileName = "notification.wav"

        /// A fresh named sound for one notification's content.
        public static var sound: UNNotificationSound {
            UNNotificationSound(named: UNNotificationSoundName(fileName))
        }
    }
#endif
