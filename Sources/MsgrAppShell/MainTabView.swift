import MsgrChatsFeature
import MsgrDesign
import MsgrSettingsFeature
import MsgrStoriesFeature
import SwiftUI

/// The four-tab navigation the Main artboard's bottom bar shows (design/msgr/Main.dc.html) — Chats, Calls, Stories,
/// Settings, in that order, Chats selected at launch. `ShellView` shows it once a device credential exists.
///
/// The selected tab tints `MsgrColor.accent`, unselected tabs `MsgrColor.muted`; the system tab bar keeps every item at
/// least `MsgrMetric.minHitTarget` tall.
///
/// `chatList` is the Chats tab's model (`AppEnvironment.makeChatList`); nil renders the Chats header over an empty
/// list. `makeConversation` builds the screen a chat row opens (`AppEnvironment.makeConversation`); nil opens nothing.
/// `privacy` is the Settings tab's Privacy screen model (`AppEnvironment.makePrivacySettings`, MSGR-4.8-IOS);
/// `makeUsername` builds the Username screen its Username row opens (`AppEnvironment.makeUsername`, MSGR-4.9-IOS);
/// `makeLinkedDevices` the Linked devices screen (`AppEnvironment.makeLinkedDevices`, MSGR-7.3-IOS).
///
/// MSGR-32.1-IOS: the COMPACT layout of `AdaptiveShellView`. The selected tab, both navigation paths and the open
/// conversation live in the shared `ShellState` the regular `SplitShellView` also reads, and the routes that move them
/// (notification taps, shares, Go to chat) are `ShellRouting`, applied once outside the layout switch.
struct MainTabView: View {
    /// The active tab's tint (MSGR-27.7-IOS: the FLAT accent, never the fade; AccentOnFadeRenderTests draws it).
    static let selectedTabTint = MsgrColor.accent

    /// The one shell state both layouts share (MSGR-32.1-IOS).
    @Bindable var state: ShellState
    /// The destination screens and their factories (`ShellDestinations`, shared with the sidebar layout).
    let destinations: ShellDestinations

    var body: some View {
        TabView(selection: $state.selection) {
            ForEach(visibleTabs) { tab in
                destinations.screen(tab, state: state)
                    .background(TabBarIdentifiers(tabs: visibleTabs))
                    .tabItem {
                        // SwiftUI re-applies each tab's accessibility properties after launch (iOS 26), replacing a
                        // `TabBarIdentifiers` stamp with the symbol name unless the label carries the identifier.
                        Label(tab.title, systemImage: tab.systemImage)
                            .accessibilityIdentifier(tab.accessibilityIdentifier)
                    }
                    .tag(tab)
            }
        }
        // MSGR-23.3-IOS: changing the ForEach's tab set in place leaves the surviving selected tab's content blank
        // (the Privacy screen the Stories switch sits on disappeared). A new tab set is a new TabView instead; the
        // selection and both navigation paths live in the shell state, so it reopens exactly where the user was.
        .id(visibleTabs)
        .tint(Self.selectedTabTint)
        #if DEBUG
            .onAppear { AdaptiveShellProbe.record(.compact, state: state) }
            .adaptiveFrameProbe(.tabView)
        #endif
    }

    private var visibleTabs: [MsgrTab] {
        destinations.visibleTabs
    }
}

/// The bottom bar's tabs, in the design's order. `accessibilityIdentifier` is stable for UI tests; it reaches
/// the tab bar buttons through the `.tabItem` label and, where SwiftUI does not carry it over, `TabBarIdentifiers`.
enum MsgrTab: String, CaseIterable, Identifiable, Sendable {
    case chats
    case calls
    case stories
    case settings

    static func visible(storiesEnabled: Bool) -> [MsgrTab] {
        allCases.filter { storiesEnabled || $0 != .stories }
    }

    static func repairedSelection(_ selection: MsgrTab, visible: [MsgrTab]) -> MsgrTab {
        visible.contains(selection) ? selection : .chats
    }

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .chats: "Chats"
        case .calls: "Calls"
        case .stories: "Stories"
        case .settings: "Settings"
        }
    }

    /// SF Symbols closest to the artboard's bar icons (speech bubble, handset, dashed ring, sliders).
    var systemImage: String {
        switch self {
        case .chats: "bubble.left"
        case .calls: "phone"
        case .stories: "circle.dashed"
        case .settings: "slider.horizontal.3"
        }
    }

    var accessibilityIdentifier: String {
        "tab-\(rawValue)"
    }

    @MainActor @ViewBuilder
    func screen(
        chatList: ChatListModel?,
        chatPath: Binding<[ChatsRoute]> = .constant([]),
        settingsPath: Binding<[SettingsRoute]> = .constant([]),
        makeConversation: ConversationFactory?,
        privacy: PrivacySettingsModel?,
        makeUsername: UsernameFactory?,
        makeProfile: ProfileFactory? = nil,
        makeNotifications: NotificationsFactory? = nil,
        makeLinkedDevices: LinkedDevicesFactory? = nil,
        makeSecureBackups: SecureBackupsFactory? = nil,
        callHistory: CallHistoryModel? = nil,
        stories: StoriesModel? = nil,
        cameraQR: CameraQRActions? = nil,
        appearance: AppearanceSettingModel? = nil,
        showsConversationInDetail: Bool = false,
        onConversationVisibility: @escaping @MainActor (String, Bool) -> Void = { _, _ in }
    ) -> some View {
        switch self {
        case .chats:
            ChatsView(
                model: chatList, makeConversation: makeConversation, path: chatPath, cameraQR: cameraQR,
                stories: privacy?.preferences.stories == false ? nil : stories,
                showsConversationInDetail: showsConversationInDetail,
                onConversationVisibility: onConversationVisibility
            )
        case .calls: CallsView(model: callHistory)
        // The Stories header offers the same camera and Photos menu as Chats.
        case .stories: StoriesView(model: stories, opensCamera: true)
        case .settings:
            SettingsView(
                privacy: privacy,
                makeUsername: makeUsername,
                makeProfile: makeProfile,
                makeNotifications: makeNotifications,
                makeLinkedDevices: makeLinkedDevices,
                makeSecureBackups: makeSecureBackups,
                appearance: appearance,
                path: settingsPath
            )
        }
    }
}
