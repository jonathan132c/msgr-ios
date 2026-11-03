import MsgrNotificationService

/// The Notification Service Extension's principal class (MSGR-4.21-IOS; `NSExtensionPrincipalClass` in the generated
/// Info.plist). A thin shim, like App/MsgrApp.swift: every behaviour lives in MsgrNotificationService's
/// `NotificationServiceCore`, which `swift test` drives through this same entry point.
final class NotificationService: NotificationServiceCore {}
