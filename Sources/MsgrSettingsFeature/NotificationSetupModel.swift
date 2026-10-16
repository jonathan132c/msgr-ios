import Observation

/// The Notifications screen's state (MSGR-2.9-IOS), macOS-buildable so every state is pinned by `swift test`.
///
/// Invariants:
/// - The status is re-read from the system on every `refresh()` (the screen calls it on appear and on every return to
///   the foreground), never cached across them, so an upgraded account's real choice — made on an earlier build — is
///   reported as it is and never reset.
/// - The system prompt is requested ONLY from `turnOn()`, a user action, and only while the status is
///   `.notDetermined`; `.denied` offers Open Settings and its copy never promises that a prompt will appear;
///   `.authorized` reports On and requests nothing.
/// - A grant calls `onAuthorized` (the shell registers for the APNs token).
@MainActor
@Observable
public final class NotificationSetupModel {
    /// What the screen's one button does.
    public enum Action: Equatable, Sendable {
        /// Show the system prompt.
        case turnOn
        /// Open msgr's page in the Settings app.
        case openSettings
    }

    /// The last status read; nil before the first read.
    public private(set) var status: NotificationAuthorization?
    /// Whether a prompt is up.
    public private(set) var isRequesting = false

    @ObservationIgnored private let authorizer: any NotificationAuthorizing
    @ObservationIgnored private let openSettingsApp: @MainActor () -> Void
    @ObservationIgnored private let onAuthorized: @MainActor () -> Void

    public init(
        authorizer: any NotificationAuthorizing,
        openSettings: @escaping @MainActor () -> Void,
        onAuthorized: @escaping @MainActor () -> Void = {}
    ) {
        self.authorizer = authorizer
        openSettingsApp = openSettings
        self.onAuthorized = onAuthorized
    }

    /// The status line: "On", "Off", "Not set up", "Delivered quietly" or "On for now"; "Checking…" before a read.
    public var statusText: String {
        switch status {
        case nil: "Checking…"
        case .notDetermined: "Not set up"
        case .denied: "Off"
        case .authorized: "On"
        case .provisional: "Delivered quietly"
        case .ephemeral: "On for now"
        }
    }

    /// What the screen explains under the status.
    public var detail: String {
        switch status {
        case nil:
            ""
        case .notDetermined:
            "Turn on notifications to see when a message arrives. They show who it is from and \"New message\" — "
                + "never what it says."
        case .denied:
            "Notifications are off for msgr. To see when a message arrives, turn on Allow Notifications for msgr "
                + "in the Settings app."
        case .authorized:
            "You will see when a message arrives: who it is from and \"New message\" — never what it says."
        case .provisional:
            "Messages arrive quietly in Notification Center, without a banner or sound. To change that, open "
                + "msgr's notification settings in the Settings app."
        case .ephemeral:
            "Notifications are on for a limited time."
        }
    }

    /// The button the screen shows, or nil when there is nothing to do.
    public var action: Action? {
        switch status {
        case .notDetermined: .turnOn
        case .denied, .provisional: .openSettings
        case nil, .authorized, .ephemeral: nil
        }
    }

    /// The button's title.
    public var actionTitle: String? {
        switch action {
        case .turnOn: "Turn on notifications"
        case .openSettings: "Open Settings"
        case nil: nil
        }
    }

    /// Re-reads the system status.
    public func refresh() async {
        status = await authorizer.status()
        if status == .authorized {
            onAuthorized()
        }
    }

    /// The button was tapped.
    public func perform() async {
        switch action {
        case .turnOn: await turnOn()
        case .openSettings: openSettingsApp()
        case nil: break
        }
    }

    /// Shows the system prompt for alerts and sounds, once per tap, only while undetermined; then re-reads the status.
    public func turnOn() async {
        guard status == .notDetermined, !isRequesting else { return }
        isRequesting = true
        _ = await authorizer.requestAlertSound()
        isRequesting = false
        await refresh()
    }
}
