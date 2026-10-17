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
/// - "Show message text" (MSGR-4.10-IOS) saves through `MessagePreviewStoring` the moment it changes; a save that fails
///   reverts the switch and sets `previewFailure`, so the screen never shows a choice that is not stored. While the
///   stored choice cannot be read the switch shows Off (notifications then show "New message" — the delivery path
///   fails closed the same way). The detail copy says what a notification shows under the current choice.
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

    /// What a failed "Show message text" action says.
    public enum PreviewFailure: Equatable, Sendable {
        case couldNotLoad
        case couldNotSave

        public var message: String {
            switch self {
            case .couldNotLoad: "Could not read your notification settings."
            case .couldNotSave: "Could not save that setting. Try again."
            }
        }
    }

    /// The switch's label.
    public static let previewLabel = "Show message text"

    /// The last status read; nil before the first read.
    public private(set) var status: NotificationAuthorization?
    /// Whether a prompt is up.
    public private(set) var isRequesting = false
    /// Whether notifications show the message's text ("Show message text").
    public private(set) var showsMessageText: Bool
    /// The last failed "Show message text" load or save.
    public private(set) var previewFailure: PreviewFailure?

    @ObservationIgnored private let authorizer: any NotificationAuthorizing
    @ObservationIgnored private let previews: (any MessagePreviewStoring)?
    @ObservationIgnored private let openSettingsApp: @MainActor () -> Void
    @ObservationIgnored private let onAuthorized: @MainActor () -> Void

    /// `previews` stores "Show message text" (nil: the switch is hidden and notifications read "New message").
    public init(
        authorizer: any NotificationAuthorizing,
        previews: (any MessagePreviewStoring)? = nil,
        openSettings: @escaping @MainActor () -> Void,
        onAuthorized: @escaping @MainActor () -> Void = {}
    ) {
        self.authorizer = authorizer
        self.previews = previews
        openSettingsApp = openSettings
        self.onAuthorized = onAuthorized
        if let previews {
            do {
                showsMessageText = try previews.loadMessagePreviews()
            } catch {
                showsMessageText = false
                previewFailure = .couldNotLoad
            }
        } else {
            showsMessageText = false
        }
    }

    /// Whether the screen offers the "Show message text" switch.
    public var offersPreviewSetting: Bool {
        previews != nil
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

    /// What a notification shows, under the current "Show message text" choice.
    var shownContent: String {
        showsMessageText
            ? "who it is from and what it says, unless App lock is locked"
            : "who it is from and \"New message\" — never what it says"
    }

    /// What the screen explains under the status.
    public var detail: String {
        switch status {
        case nil:
            ""
        case .notDetermined:
            "Turn on notifications to see when a message arrives. They show \(shownContent)."
        case .denied:
            "Notifications are off for msgr. To see when a message arrives, turn on Allow Notifications for msgr "
                + "in the Settings app."
        case .authorized:
            "You will see when a message arrives: \(shownContent)."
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

    /// "Show message text" was switched: stored at once; a failed save puts the switch back.
    public func setShowsMessageText(_ isOn: Bool) {
        guard let previews, isOn != showsMessageText || previewFailure == .couldNotLoad else { return }
        let previous = showsMessageText
        showsMessageText = isOn
        do {
            try previews.saveMessagePreviews(isOn)
            previewFailure = nil
        } catch {
            showsMessageText = previous
            previewFailure = .couldNotSave
        }
    }
}
