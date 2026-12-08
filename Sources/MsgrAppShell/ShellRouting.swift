import MsgrSettingsFeature
import MsgrStorage
import MsgrStoriesFeature
import SwiftUI

/// Everything outside the shell that moves its navigation — a notification tap (MSGR-2.9-IOS `NotificationRoute`),
/// the Inbox notification, the share extension's hand-off (MSGR-28.4-IOS `ShareInbox`), the story viewer's Go to chat
/// (MSGR-23.12-IOS `StoryChatRoute`) — plus the in-app banner's visible conversation (MSGR-19.2-IOS), written to the
/// ONE `ShellState` (MSGR-32.1-IOS). Applied once, outside the compact / regular switch, so each route is handled
/// exactly once whichever layout is showing, and a size-class flip neither drops nor repeats one.
struct ShellRouting: ViewModifier {
    @Bindable var state: ShellState
    let makeConversation: ConversationFactory?
    let privacy: PrivacySettingsModel?
    let inAppBanner: InAppBannerModel?
    let stories: StoriesModel?
    /// A tap is delivered before the scene is active, while storage is still suspended (rollback-journal mode refuses
    /// every read then); its lookup waits for `.active`, which ShellView's scene handler resumes storage on first.
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: visibleTabs, initial: true) { _, tabs in
                state.repairSelection(visible: tabs)
            }
            .onChange(of: state.visibleConversationID, initial: true) { _, id in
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
                state.showChatList()
            }
            .task(id: TapRoute(messageID: NotificationRoute.shared.pendingMessageID, active: scenePhase == .active)) {
                // Without a pending tap there is nothing to resolve: returning before touching the store or awaiting
                // keeps a plain launch from re-laying the tab bar, which dropped the `tab-*` identifiers
                // `TabBarIdentifiers` set.
                guard makeConversation != nil, NotificationRoute.shared.pendingMessageID != nil, scenePhase == .active
                else { return }
                let database = AppEnvironment.launch.database
                if let conversation = await NotificationRoute.shared.resolve(using: { messageID in
                    try MessageStore(database: database.database()).notificationConversation(messageID: messageID)
                }) {
                    state.openConversation(conversation)
                    #if DEBUG
                        if UITestInAppBanner.isRequested {
                            UITestInAppBanner.shared.recordOpenedConversation(conversation)
                        }
                    #endif
                }
            }
            .task(id: ShareRoute(active: scenePhase == .active, openConversation: state.openConversationID)) {
                await placeShares()
            }
    }

    /// MSGR-28.4-IOS: places what the share extension handed over and opens its conversation — only while the shell is
    /// active and no conversation screen is up (one that is up is closed first — only for a share no pass has tried
    /// yet, so a share that cannot be placed never closes it again — so its own draft write is queued before the
    /// shared text is merged into the stored draft).
    private func placeShares() async {
        guard makeConversation != nil, scenePhase == .active, ShareInbox.drainsShares else { return }
        let drain = AppEnvironment.launch.shareInboxDrain
        guard state.openConversationID == nil else {
            if await ShareInbox.shared.hasUntriedShare(using: drain), scenePhase == .active {
                state.chatPath = []
            }
            return
        }
        guard let conversation = await ShareInbox.shared.placePending(using: drain) else { return }
        state.openConversation(conversation)
    }

    private func openStoryChat() {
        guard stories?.isViewerOnScreen != true, let conversation = StoryChatRoute.shared.consume() else { return }
        state.openConversation(conversation)
    }

    private var visibleTabs: [MsgrTab] {
        MsgrTab.visible(storiesEnabled: privacy?.preferences.stories ?? true)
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
