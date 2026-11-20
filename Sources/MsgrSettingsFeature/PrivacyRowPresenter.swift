import Foundation
import MsgrCore

/// One row of the Privacy screen, in the artboard's order (design/msgr/Privacy.dc.html).
public enum PrivacyRowKind: String, CaseIterable, Sendable {
    case username
    case numberVisibility = "number-visibility"
    case findByNumber = "find-by-number"
    case readReceipts = "read-receipts"
    case typingIndicators = "typing-indicators"
    /// MSGR-5.13-IOS: "Generate link previews".
    case linkPreviews = "link-previews"
    case defaultTimer = "default-timer"
    case stories
    case appLock = "app-lock"
    case blockScreenshots = "block-screenshots"
    case relayCalls = "relay-calls"
    case registrationLock = "registration-lock"
    case linkedDevices = "linked-devices"
    case secureBackups = "secure-backups"
}

/// What one row shows: its label, a value (value rows) or a switch state (toggle rows), whether it draws a chevron and
/// whether it can be tapped. `accessibilityIdentifier` is `privacy-row-<kind>`.
public struct PrivacyRow: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// A trailing value; `isUsername` draws it in the accent mono face.
        case value(String, isUsername: Bool)
        /// A switch.
        case toggle(isOn: Bool)
    }

    public let kind: PrivacyRowKind
    public let label: String
    public let content: Content
    public let showsChevron: Bool
    public let isInteractive: Bool

    public var id: String {
        kind.rawValue
    }

    public var accessibilityIdentifier: String {
        "privacy-row-\(kind.rawValue)"
    }

    /// The text value, or "On" / "Off" for a switch (the accessibility value).
    public var valueText: String {
        switch content {
        case let .value(text, _): text
        case let .toggle(isOn): isOn ? "On" : "Off"
        }
    }
}

/// One section: its header and rows. `accessibilityIdentifier` is `privacy-section-<id>`.
public struct PrivacySection: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let rows: [PrivacyRow]

    public var accessibilityIdentifier: String {
        "privacy-section-\(id)"
    }
}

/// MSGR-20.5-IOS: the Privacy screen's "In-app sounds" switch and its footer, drawn right after the Messages section.
/// Deliberately NOT a `PrivacyRowKind` nor a row of `PrivacyRowPresenter.sections`, which hold the screen's
/// fourteen rows: it exists only where the shell wires an `InAppSoundsStoring`. The footer says what the switch covers
/// — the in-app cues only, never the system notification's sound.
public struct InAppSoundsRow: Equatable, Sendable {
    /// The section it follows (`PrivacySection.id`).
    public static let followsSection = "messages"

    public let isOn: Bool
    public let label = "In-app sounds"
    public let footer = "Play a sound for messages you send and receive while the app is open"
    public let accessibilityIdentifier = "privacy-row-in-app-sounds"
    public let footerAccessibilityIdentifier = "privacy-row-in-app-sounds-footer"

    public init(isOn: Bool) {
        self.isOn = isOn
    }

    /// "On" / "Off", as a switch row reads.
    public var valueText: String {
        isOn ? "On" : "Off"
    }
}

/// Turns the preferences and the account facts into the Privacy screen's four sections and fourteen rows, in the
/// artboard's order and with its labels (plus MSGR-5.13-IOS's Generate link previews after Typing indicators, which
/// the artboard predates). Pure, so the order, labels, values and which rows are inert are pinned by
/// `swift test` without a simulator.
///
/// Username opens the Username screen (MSGR-4.9-IOS). Who can find me by number (MSGR-2.9-IOS) shows the stored
/// `PrivacyPreferences.findByNumber` and opens its Everyone / Nobody chooser; it is separate from Who can see my
/// number. Default timer for new chats reads the stored `defaultTimerSeconds` ("Off", "1 week", …) and opens the
/// Disappearing messages list (MSGR-5.3-IOS). Linked devices reads "N of 5" — N is every device `GET /devices`
/// returns, this phone included — and opens the Linked devices screen (MSGR-7.3-IOS). Secure backups (MSGR-9.3-IOS)
/// opens recovery-key setup and reads the stored `BackupState` — "Off", "Pending first backup" after a setup that has
/// not uploaded yet, "On" only after MSGR-9.4-IOS's first upload — never a timestamp.
public enum PrivacyRowPresenter {
    /// MSGR-9.7-IOS: `backupLastVerified` (the server-verified last backup, `GET /backups/info`) and `now` fill the
    /// Secure backups row's "On · last backup <relative>" (`secureBackupsValue`).
    public static func sections(
        preferences: PrivacyPreferences,
        account: AccountSummary,
        hasDiscoverabilityChoice: Bool = true,
        backupLastVerified: Date? = nil,
        now: Date = Date()
    ) -> [PrivacySection] {
        [
            reachSection(
                preferences: preferences,
                account: account,
                hasDiscoverabilityChoice: hasDiscoverabilityChoice
            ),
            messagesSection(preferences: preferences),
            deviceSection(preferences: preferences),
            accountSection(
                preferences: preferences,
                account: account,
                backupValue: secureBackupsValue(state: account.backupState, lastVerified: backupLastVerified, now: now)
            ),
        ]
    }

    /// MSGR-20.5-IOS: the In-app sounds row, outside `sections`.
    public static func inAppSounds(isOn: Bool) -> InAppSoundsRow {
        InAppSoundsRow(isOn: isOn)
    }

    private static func reachSection(
        preferences: PrivacyPreferences, account: AccountSummary, hasDiscoverabilityChoice: Bool
    ) -> PrivacySection {
        PrivacySection(id: "reach", title: "How people reach you", rows: [
            PrivacyRow(
                kind: .username,
                label: "Username",
                content: .value(account.username ?? "Not set", isUsername: account.username != nil),
                showsChevron: true,
                isInteractive: true
            ),
            PrivacyRow(
                kind: .numberVisibility,
                label: "Who can see my number",
                content: .value(preferences.numberVisibility.displayName, isUsername: false),
                showsChevron: false,
                isInteractive: true
            ),
            PrivacyRow(
                kind: .findByNumber,
                label: "Who can find me by number",
                content: .value(
                    hasDiscoverabilityChoice ? preferences.findByNumber.displayName : "Choose…",
                    isUsername: false
                ),
                showsChevron: false,
                isInteractive: true
            ),
        ])
    }

    private static func messagesSection(preferences: PrivacyPreferences) -> PrivacySection {
        PrivacySection(id: "messages", title: "Messages", rows: [
            toggle(.readReceipts, "Read receipts", preferences.readReceipts),
            toggle(.typingIndicators, "Typing indicators", preferences.typingIndicators),
            toggle(.linkPreviews, "Generate link previews", preferences.linkPreviews),
            PrivacyRow(
                kind: .defaultTimer,
                label: "Default timer for new chats",
                content: .value(DisappearingTimer.label(seconds: preferences.defaultTimerSeconds), isUsername: false),
                showsChevron: true,
                isInteractive: true
            ),
            toggle(.stories, "Stories", preferences.stories),
        ])
    }

    private static func deviceSection(preferences: PrivacyPreferences) -> PrivacySection {
        PrivacySection(id: "device", title: "This device", rows: [
            toggle(.appLock, "App lock", preferences.appLock),
            toggle(.blockScreenshots, "Block screenshots", preferences.blockScreenshots),
            toggle(.relayCalls, "Always relay calls", preferences.alwaysRelayCalls),
        ])
    }

    private static func accountSection(
        preferences: PrivacyPreferences, account: AccountSummary, backupValue: String
    ) -> PrivacySection {
        PrivacySection(id: "account", title: "Account", rows: [
            PrivacyRow(
                kind: .registrationLock,
                label: "Registration lock PIN",
                content: .value(preferences.registrationLockOn ? "On" : "Off", isUsername: false),
                showsChevron: false,
                isInteractive: true
            ),
            PrivacyRow(
                kind: .linkedDevices,
                label: "Linked devices",
                content: .value(
                    account.linkedDevices.map { "\($0.linked) of \($0.limit)" } ?? "None",
                    isUsername: false
                ),
                showsChevron: true,
                isInteractive: true
            ),
            PrivacyRow(
                kind: .secureBackups,
                label: "Secure backups",
                content: .value(backupValue, isUsername: false),
                showsChevron: true,
                isInteractive: true
            ),
        ])
    }

    private static func toggle(_ kind: PrivacyRowKind, _ label: String, _ isOn: Bool) -> PrivacyRow {
        PrivacyRow(kind: kind, label: label, content: .toggle(isOn: isOn), showsChevron: false, isInteractive: true)
    }
}
