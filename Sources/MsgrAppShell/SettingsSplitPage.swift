import MsgrDesign
import MsgrSettingsFeature

/// One page of the regular-width Settings split (MSGR-32.7-IOS, design/msgr/iPadSettings.dc.html): the profile row and
/// the eleven list rows, in the artboard's order (`groups`). Selecting a page shows its EXISTING phone screen in the
/// detail column; a page this repo has no phone screen for (`opens(in:)` false) is drawn as the artboard does but is
/// inert — it never changes the selection, so no screen is invented here.
enum SettingsPage: String, CaseIterable, Hashable {
    case profile
    case account
    case linkedDevices = "linked-devices"
    case appearance
    case chats
    case stories
    case notifications
    case privacy
    case dataAndStorage = "data-and-storage"
    case secureBackups = "secure-backups"
    case help

    /// The list's three cards, in the artboard's `groupDefs` order. Profile is its own row above them.
    static let groups: [[SettingsPage]] = [
        [.account, .linkedDevices, .appearance],
        [.chats, .stories, .notifications, .privacy, .dataAndStorage, .secureBackups],
        [.help],
    ]

    /// The row's label.
    var title: String {
        switch self {
        case .profile: "You"
        case .account: "Account"
        case .linkedDevices: "Linked devices"
        case .appearance: "Appearance"
        case .chats: "Chats"
        case .stories: "Stories"
        case .notifications: "Notifications"
        case .privacy: "Privacy"
        case .dataAndStorage: "Data and storage"
        case .secureBackups: "Secure backups"
        case .help: "Help"
        }
    }

    /// The stable UI-test identifier, `settings-split-row-<kebab>`.
    var identifier: String {
        "settings-split-row-\(rawValue)"
    }

    /// Whether selecting this page has a screen to show: the page's existing phone screen, wired in `destinations`.
    func opens(in destinations: ShellDestinations) -> Bool {
        switch self {
        case .profile: destinations.makeProfile != nil
        case .linkedDevices: destinations.makeLinkedDevices != nil
        case .appearance: true
        case .notifications: destinations.makeNotifications != nil
        case .privacy: destinations.privacy != nil
        case .secureBackups: destinations.makeSecureBackups != nil
        case .account, .chats, .stories, .dataAndStorage, .help: false
        }
    }
}

/// The trailing meta text of a list row (the artboard's `groupDefs` second column), read from the same models the
/// phone screens read so it can never diverge from them.
@MainActor
enum SettingsSplitPresenter {
    static func meta(
        for page: SettingsPage, destinations: ShellDestinations, appearance: AppearanceSettingModel?
    ) -> String {
        switch page {
        case .linkedDevices:
            // MSGR-32.15-IOS: a linked device never shows the phone's device count.
            destinations.privacy.map {
                SettingsRowBuilder.linkedDevicesMeta(in: $0.accountMode, count: $0.account.linkedDevices?.linked)
            } ?? ""
        case .appearance:
            SettingsAppearanceGroup.title(for: appearance?.choice ?? .default)
        case .secureBackups:
            destinations.privacy?.sections.flatMap(\.rows).first { $0.kind == .secureBackups }?.valueText ?? ""
        case .profile, .account, .chats, .stories, .notifications, .privacy, .dataAndStorage, .help:
            ""
        }
    }
}
