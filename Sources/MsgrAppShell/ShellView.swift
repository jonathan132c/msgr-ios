import MsgrChatsFeature
import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The app shell's root view and launch router: registration while the Keychain holds no complete registration, the
/// four-tab `MainTabView` otherwise.
///
/// Creating it runs the launch checks once (`AppEnvironment.launch`: a non-https `MSGR_BASE_URL` is a fatal error),
/// installs the tab bar style and reads `CredentialStore.launchState()` — which deletes a corrupt credential (one
/// without its identity key pair) so registration restarts. It switches to the tabs when registration completes.
///
/// A registered device also owns its prekey lifecycle (`PreKeySetupModel`, MSGR-4.4-IOS): registration completion
/// starts the initial upload before the tabs show, a later launch resumes an unfinished one, and every return to the
/// foreground runs `rotateIfNeeded`. While the initial upload is outstanding a non-blocking "Finishing setup…" banner
/// sits over the tabs; a refused identity replaces the tabs with the Re-register screen. It also owns the Chats tab's
/// `ChatListModel` (MSGR-4.5-IOS), built when the device is registered, over the same shared database, and hands the
/// Chats tab the factory for the conversation screen a row opens (MSGR-4.6-IOS).
public struct ShellView: View {
    @State private var route: LaunchState
    @State private var preKeySetup: PreKeySetupModel?
    @State private var chatList: ChatListModel?
    @Environment(\.scenePhase) private var scenePhase

    public init() {
        let environment = AppEnvironment.launch
        TabBarStyle.install()
        let route = environment.credentialStore.launchState()
        _route = State(initialValue: route)
        if case let .registered(credential) = route {
            _preKeySetup = State(initialValue: environment.makePreKeySetup(credential: credential))
            _chatList = State(initialValue: environment.makeChatList())
        }
    }

    public var body: some View {
        Group {
            switch route {
            case .needsRegistration:
                RegistrationRootView { credential in
                    let setup = AppEnvironment.launch.makePreKeySetup(credential: credential)
                    setup?.start()
                    preKeySetup = setup
                    chatList = AppEnvironment.launch.makeChatList()
                    route = .registered(credential)
                }
            case .registered:
                if preKeySetup?.state == .reregisterRequired {
                    ReregisterRequiredView {
                        AppEnvironment.launch.credentialStore.clear()
                        preKeySetup = nil
                        chatList?.stop()
                        chatList = nil
                        route = .needsRegistration
                    }
                } else {
                    MainTabView(chatList: chatList, makeConversation: conversationFactory)
                        .overlay(alignment: .top) {
                            if preKeySetup?.state == .finishing {
                                FinishingSetupBanner()
                            }
                        }
                        .task {
                            preKeySetup?.start()
                        }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                preKeySetup?.rotateIfNeeded()
            }
        }
        .preferredColorScheme(.dark)
    }

    /// The conversation screens for the registered credential (MSGR-4.6-IOS), or nil before registration.
    private var conversationFactory: ConversationFactory? {
        guard case let .registered(credential) = route else { return nil }
        return { conversationID in
            AppEnvironment.launch.makeConversation(conversationID: conversationID, credential: credential)
        }
    }
}
