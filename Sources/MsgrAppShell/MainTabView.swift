import MsgrChatsFeature
import MsgrDesign
import MsgrSettingsFeature
import MsgrStorage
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
struct MainTabView: View {
    /// The active tab's tint (MSGR-27.7-IOS: the FLAT accent, never the fade; AccentOnFadeRenderTests draws it).
    static let selectedTabTint = MsgrColor.accent

    let chatList: ChatListModel?
    let makeConversation: ConversationFactory?
    let privacy: PrivacySettingsModel?
    let makeUsername: UsernameFactory?
    /// The Profile and Notifications screens (MSGR-2.9-IOS); nil opens nothing.
    var makeProfile: ProfileFactory?
    var makeNotifications: NotificationsFactory?
    var makeLinkedDevices: LinkedDevicesFactory?
    /// Secure-backup setup (MSGR-9.3-IOS, `AppEnvironment.makeBackupSetup`); nil opens nothing.
    var makeSecureBackups: SecureBackupsFactory?
    /// The Calls tab's call history (MSGR-8.8-IOS); nil shows the empty state.
    var callHistory: CallHistoryModel?
    var inAppBanner: InAppBannerModel?
    var stories: StoriesModel?
    /// The camera's QR actions (MSGR-31.12-IOS, `AppEnvironment.makeCameraQR`); nil opens nothing from a chip.
    var cameraQR: CameraQRActions?
    @State private var appearedConversation: String?
    @State private var selection: MsgrTab = .chats
    @State private var chatPath: [ChatsRoute] = []
    /// Held here, not in the tab: the Stories switch changes `visibleTabs`, which rebuilds the TabView (`.id`).
    @State private var settingsPath: [SettingsRoute] = []
    /// A tap is delivered before the scene is active, while storage is still suspended (rollback-journal mode refuses
    /// every read then); its lookup waits for `.active`, which ShellView's scene handler resumes storage on first.
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $selection) {
            ForEach(visibleTabs) { tab in
                tab.screen(
                    chatList: chatList,
                    chatPath: $chatPath,
                    settingsPath: $settingsPath,
                    makeConversation: makeConversation,
                    privacy: privacy,
                    makeUsername: makeUsername,
                    makeProfile: makeProfile,
                    makeNotifications: makeNotifications,
                    makeLinkedDevices: makeLinkedDevices,
                    makeSecureBackups: makeSecureBackups,
                    callHistory: callHistory,
                    stories: stories,
                    cameraQR: cameraQR,
                    // MSGR-25.1-IOS: the Settings tab's Appearance control drives the one app-wide model.
                    appearance: AppearanceSettingModel.shared,
                    onConversationVisibility: { id, visible in
                        if visible {
                            appearedConversation = id
                        } else if appearedConversation == id {
                            appearedConversation = nil
                        }
                    }
                )
                .background(TabBarIdentifiers(tabs: visibleTabs))
                .tabItem {
                    // SwiftUI re-applies each tab's accessibility properties after launch (iOS 26), replacing a
                    // `TabBarIdentifiers` stamp with the symbol name unless the label carries the identifier itself.
                    Label(tab.title, systemImage: tab.systemImage)
                        .accessibilityIdentifier(tab.accessibilityIdentifier)
                }
                .tag(tab)
            }
        }
        // MSGR-23.3-IOS: changing the ForEach's tab set in place leaves the surviving selected tab's content blank
        // (the Privacy screen the Stories switch sits on disappeared). A new tab set is a new TabView instead; the
        // selection and both navigation paths live here, so it reopens exactly where the user was.
        .id(visibleTabs)
        .tint(Self.selectedTabTint)
        .onChange(of: visibleTabs, initial: true) { _, tabs in
            selection = MsgrTab.repairedSelection(selection, visible: tabs)
        }
        .onChange(of: visibleConversationID, initial: true) { _, id in
            guard let inAppBanner else { return }
            var context = inAppBanner.context
            context.visibleConversationID = id
            inAppBanner.updateContext(context)
        }
        // MSGR-23.12-IOS: the story viewer's More options › Go to chat, once its cover finished dismissing (a push
        // while the cover is still leaving draws an empty destination).
        .onChange(of: StoryChatRoute.shared.pendingConversationID) { _, _ in openStoryChat() }
        .onChange(of: stories?.isViewerOnScreen) { _, _ in openStoryChat() }
        .task(id: NotificationRoute.shared.pendingInboxRequest) {
            guard NotificationRoute.shared.consumeInboxRequest() else { return }
            selection = .chats
            chatPath = []
        }
        .task(id: TapRoute(messageID: NotificationRoute.shared.pendingMessageID, active: scenePhase == .active)) {
            // Without a pending tap there is nothing to resolve: returning before touching the store or awaiting keeps
            // a plain launch from re-laying the tab bar, which dropped the `tab-*` identifiers `TabBarIdentifiers` set.
            guard makeConversation != nil, NotificationRoute.shared.pendingMessageID != nil, scenePhase == .active
            else { return }
            let database = AppEnvironment.launch.database
            if let conversation = await NotificationRoute.shared.resolve(using: { messageID in
                try MessageStore(database: database.database()).notificationConversation(messageID: messageID)
            }) {
                selection = .chats
                chatPath = [.conversation(conversation)]
                #if DEBUG
                    if UITestInAppBanner.isRequested {
                        UITestInAppBanner.shared.recordOpenedConversation(conversation)
                    }
                #endif
            }
        }
        .task(id: ShareRoute(active: scenePhase == .active, openConversation: appearedConversation)) {
            await placeShares()
        }
    }

    /// MSGR-28.4-IOS: places what the share extension handed over and opens its conversation — only while the tabs are
    /// active and no conversation screen is up (one that is up is closed first — only for a share no pass has tried
    /// yet, so a share that cannot be placed never closes it again — so its own draft write is queued before the
    /// shared text is merged into the stored draft).
    private func placeShares() async {
        guard makeConversation != nil, scenePhase == .active, ShareInbox.drainsShares else { return }
        let drain = AppEnvironment.launch.shareInboxDrain
        guard appearedConversation == nil else {
            if await ShareInbox.shared.hasUntriedShare(using: drain), scenePhase == .active {
                chatPath = []
            }
            return
        }
        guard let conversation = await ShareInbox.shared.placePending(using: drain) else { return }
        selection = .chats
        chatPath = [.conversation(conversation)]
    }

    private func openStoryChat() {
        guard stories?.isViewerOnScreen != true, let conversation = StoryChatRoute.shared.consume() else { return }
        selection = .chats
        chatPath = [.conversation(conversation)]
    }

    private var visibleConversationID: String? {
        guard selection == .chats, case let .conversation(id) = chatPath.last,
              id == appearedConversation else { return nil }
        return id
    }

    private var visibleTabs: [MsgrTab] {
        MsgrTab.visible(storiesEnabled: privacy?.preferences.stories ?? true)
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
        onConversationVisibility: @escaping @MainActor (String, Bool) -> Void = { _, _ in }
    ) -> some View {
        switch self {
        case .chats:
            ChatsView(
                model: chatList, makeConversation: makeConversation, path: chatPath, cameraQR: cameraQR,
                onConversationVisibility: onConversationVisibility
            )
        case .calls: CallsView(model: callHistory)
        case .stories: StoriesView(model: stories)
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

/// The notification-tap lookup's task identity: the pending message, and whether the scene is active (storage resumed).
private struct TapRoute: Equatable {
    let messageID: String?
    let active: Bool
}

/// The share inbox's task identity (MSGR-28.4-IOS): every activation, and the open conversation closing.
private struct ShareRoute: Equatable {
    let active: Bool
    let openConversation: String?
}
