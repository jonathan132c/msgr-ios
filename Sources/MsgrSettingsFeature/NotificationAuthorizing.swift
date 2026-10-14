/// The system's notification permission for msgr, as the Notifications screen reports it (MSGR-2.9-IOS). The cases are
/// `UNAuthorizationStatus`'s, so a build-8 account's real choice is shown as it is.
public enum NotificationAuthorization: Equatable, Sendable {
    /// The user has not been asked yet: the system prompt is still available.
    case notDetermined
    /// The user turned msgr's notifications off. iOS will not ask again; only the Settings app can change it.
    case denied
    /// Alerts and sounds are allowed.
    case authorized
    /// Allowed quietly (Notification Center only) without a prompt.
    case provisional
    /// Allowed for a limited time (App Clips).
    case ephemeral
}

/// Reads and requests the notification permission. The live one (MsgrAppShell's `LiveNotificationAuthorizer`) wraps
/// `UNUserNotificationCenter`; tests record calls. Contacts permission is NOT part of this seam: the two are asked for
/// separately, each from its own screen.
public protocol NotificationAuthorizing: Sendable {
    /// The current permission (re-read every time; the user can change it in Settings at any moment).
    func status() async -> NotificationAuthorization
    /// Shows the system prompt for alerts and sounds (only meaningful while `.notDetermined`); whether it was granted.
    func requestAlertSound() async -> Bool
}
