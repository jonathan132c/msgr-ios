import MsgrChatsFeature
import MsgrDesign
import MsgrRegistration
import MsgrSecurity
import MsgrSettingsFeature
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
///
/// Live delivery (`DeliveryModel`, MSGR-4.7-IOS) is built with the registration: the socket connects on every return
/// to the foreground and closes 10 s after the app enters the background; a 4409 close puts a non-blocking "Signed in
/// elsewhere" banner over the tabs. Re-registering unregisters the push token first.
///
/// Privacy (MSGR-4.8-IOS): a registered device owns ONE `AppLockController` and ONE `PrivacySettingsModel` (the
/// Settings tab's Privacy screen). While the app lock is locked the shell shows `AppLockView` INSTEAD of the tabs, so
/// the conversation list is not in the view hierarchy until the owner authenticates; entering the background stamps the
/// time and returning after more than 30 s locks again. The persisted Block screenshots preference is published as
/// `msgrBlockScreenshots` for every `.msgrSensitiveScreen` below. The Privacy screen's Username row pushes the Username
/// screen (MSGR-4.9-IOS), built per push by `usernameFactory`.
///
/// Profiles (MSGR-2.9-IOS): a registered launch and a registration completion both create the account's one profile
/// key off the main actor (`AppEnvironment.prepareProfiles`), so an account upgraded from build 8 gets its key without
/// re-registering. The Settings tab's Profile and Notifications rows push their screens (`profileFactory`,
/// `notificationsFactory`). When registration completes in an active scene the delivery model's foreground — APNs
/// registration and the permission check — runs right away rather than waiting for a scene change.
///
/// Disappearing messages (MSGR-5.3-IOS): a registered device owns ONE `ExpiryJob`, activated on every return to the
/// foreground (a sweep, then a timer armed to the nearest expiry) and deactivated in the background; delivery sweeps it
/// after every drained batch. What expired while the app was closed is purged when the shared database opens.
public struct ShellView: View {
    @State private var route: LaunchState
    @State private var preKeySetup: PreKeySetupModel?
    @State private var chatList: ChatListModel?
    @State private var delivery: DeliveryModel?
    @State private var appLock: AppLockController?
    @State private var privacy: PrivacySettingsModel?
    @State private var expiryJob: ExpiryJob?
    @Environment(\.scenePhase) private var scenePhase

    public init() {
        let environment = AppEnvironment.launch
        TabBarStyle.install()
        let route = environment.credentialStore.launchState()
        _route = State(initialValue: route)
        if case let .registered(credential) = route {
            environment.prepareProfiles(credential: credential)
            let setup = environment.makePreKeySetup(credential: credential)
            _preKeySetup = State(initialValue: setup)
            _chatList = State(initialValue: environment.makeChatList(credential: credential))
            let live = environment.makeDelivery(credential: credential, preKeySetup: setup)
            _delivery = State(initialValue: live)
            let lock = environment.makeAppLock()
            _appLock = State(initialValue: lock)
            _privacy = State(initialValue: environment.makePrivacySettings(credential: credential, appLock: lock))
            let expiry = environment.makeExpiryJob()
            live?.expiryJob = expiry
            _expiryJob = State(initialValue: expiry)
        }
    }

    public var body: some View {
        Group {
            switch route {
            case .needsRegistration:
                RegistrationRootView { credential in
                    AppEnvironment.launch.prepareProfiles(credential: credential)
                    let setup = AppEnvironment.launch.makePreKeySetup(credential: credential)
                    setup?.start()
                    preKeySetup = setup
                    chatList = AppEnvironment.launch.makeChatList(credential: credential)
                    let live = AppEnvironment.launch.makeDelivery(credential: credential, preKeySetup: setup)
                    live?.foreground()
                    delivery = live
                    let lock = AppEnvironment.launch.makeAppLock()
                    appLock = lock
                    privacy = AppEnvironment.launch.makePrivacySettings(credential: credential, appLock: lock)
                    let expiry = AppEnvironment.launch.makeExpiryJob()
                    live?.expiryJob = expiry
                    expiry.activate()
                    expiryJob = expiry
                    route = .registered(credential)
                }
            case .registered:
                if preKeySetup?.state == .reregisterRequired {
                    ReregisterRequiredView {
                        let signingOut = delivery
                        Task { await signingOut?.signOut() }
                        NotificationRoute.shared.clear()
                        delivery = nil
                        AppEnvironment.launch.credentialStore.clear()
                        preKeySetup = nil
                        chatList?.stop()
                        chatList = nil
                        expiryJob?.deactivate()
                        expiryJob = nil
                        appLock = nil
                        privacy = nil
                        route = .needsRegistration
                    }
                } else if let appLock, appLock.isLocked {
                    AppLockView(controller: appLock)
                } else {
                    MainTabView(
                        chatList: chatList,
                        makeConversation: conversationFactory,
                        privacy: privacy,
                        makeUsername: usernameFactory,
                        makeProfile: profileFactory,
                        makeNotifications: notificationsFactory
                    )
                    .overlay(alignment: .top) {
                        if delivery?.state == .signedInElsewhere {
                            SignedInElsewhereBanner()
                        } else if preKeySetup?.state == .finishing {
                            FinishingSetupBanner()
                        }
                    }
                    .task {
                        preKeySetup?.start()
                        if scenePhase == .active {
                            delivery?.foreground()
                            expiryJob?.activate()
                        }
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                appLock?.willEnterForeground()
                preKeySetup?.rotateIfNeeded()
                delivery?.foreground()
                expiryJob?.activate()
            case .background:
                appLock?.didEnterBackground()
                delivery?.background()
                expiryJob?.deactivate()
            default:
                break
            }
        }
        .environment(\.msgrBlockScreenshots, privacy?.preferences.blockScreenshots ?? true)
        .preferredColorScheme(.dark)
    }

    /// The Username screen (MSGR-4.9-IOS) for the registered credential, tied to the Privacy screen's model so its
    /// Username row follows; nil before registration.
    private var usernameFactory: UsernameFactory? {
        guard case let .registered(credential) = route, let privacy else { return nil }
        return {
            AppEnvironment.launch.makeUsername(credential: credential, privacy: privacy)
        }
    }

    /// The Profile screen (MSGR-2.9-IOS) for the registered credential; nil before registration.
    private var profileFactory: ProfileFactory? {
        guard case let .registered(credential) = route else { return nil }
        return { AppEnvironment.launch.makeProfile(credential: credential) }
    }

    /// The Notifications screen (MSGR-2.9-IOS); nil before registration.
    private var notificationsFactory: NotificationsFactory? {
        guard case .registered = route else { return nil }
        return { AppEnvironment.launch.makeNotificationSetup() }
    }

    /// The conversation screens for the registered credential (MSGR-4.6-IOS), or nil before registration.
    private var conversationFactory: ConversationFactory? {
        guard case let .registered(credential) = route else { return nil }
        return { conversationID in
            AppEnvironment.launch.makeConversation(conversationID: conversationID, credential: credential)
        }
    }
}
