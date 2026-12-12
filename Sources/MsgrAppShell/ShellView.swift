import MsgrAPI
import MsgrCallFeature
import MsgrChatsFeature
import MsgrDesign
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStoriesFeature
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
/// time and returning after more than 30 s locks again. Delivery holds the same controller (weakly), so a notification
/// hides its message text while the lock requires authentication (MSGR-4.10-IOS). The persisted Block screenshots
/// preference is published as `msgrBlockScreenshots` for every `.msgrSensitiveScreen` below. The Privacy screen's
/// Username row pushes the Username screen (MSGR-4.9-IOS), built per push by `usernameFactory`.
///
/// Every launch of a registered device (and a completed registration or recovered launch) reconciles the local block
/// flags with the server's block list (`AppEnvironment.reconcileBlocks`, MSGR-5.7-IOS) and refreshes the camera's HD
/// default (`refreshHDDefault`, MSGR-31.6-IOS), best-effort, never in a UI-test launch.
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
///
/// Message links (MSGR-5.11-IOS) open in the system browser (`MessageLinkOpening`); a DEBUG UI-test launch installs
/// `UITestOpenURLProbe`'s recorder in its place, so no test ever leaves the app.
///
/// Calls (MSGR-8.3-IOS): a registered device owns ONE `CallPresentation` over the process's ONE `CallCoordinator`
/// (the same one live delivery hands incoming call steps to); its active call is presented full screen over the tabs.
/// MSGR-8.8-IOS: it also owns the Calls tab's `CallHistoryModel`, reading what the stack's `CallHistoryRecorder` wrote.
/// MSGR-8.6-IOS: a minimized call shows the green `ActiveCallBanner` above the tabs until it is restored or ends.
///
/// Onboarding (MSGR-4.19-IOS): a registered account with no username that has not finished onboarding sees the
/// onboarding flow (username, then the skippable profile and find contacts steps) INSTEAD of the tabs — after the
/// Re-register screen and the app lock, before anything else (`OnboardingGate`, built in both construction paths).
/// A username already set, or a completed onboarding, goes straight to the tabs.
public struct ShellView: View {
    // The account's services are internal (not private) so ShellView+Unlink.swift can stop and drop them.
    @State var route: LaunchState
    @State var preKeySetup: PreKeySetupModel?
    @State var chatList: ChatListModel?
    @State var delivery: DeliveryModel?
    @State var appLock: AppLockController?
    @State var privacy: PrivacySettingsModel?
    @State var expiryJob: ExpiryJob?
    @State var stories: StoriesModel?
    @State var storyExpiryJob: StoryExpiryJob?
    @State var foregroundStarted = false
    @State private var registrationInstallation = RegistrationInstallation()
    /// An invite link being joined (MSGR-6.3-IOS), shown as a banner over the tabs.
    @State private var groupJoin: GroupJoinState?
    /// The active-call presentation (MSGR-8.3-IOS): the call screen over the tabs while a call is up.
    @State var calls: CallPresentation?
    /// The Calls tab's call history (MSGR-8.8-IOS).
    @State var callHistory: CallHistoryModel?
    /// The onboarding gate (MSGR-4.19-IOS): while it blocks, onboarding shows instead of the tabs.
    @State var onboarding: OnboardingGate?
    @State var shell = ShellState() // MSGR-32.1-IOS: the ONE navigation state both layouts share.
    /// MSGR-32.8-IOS: the ONE coordinator that erases a linked iPad (notice, rejection, confirmed unlink); nil on a
    /// launch with nothing to erase (no App Group container, a UI-test launch).
    @State var unlink: DeviceUnlink?
    /// MSGR-32.8-IOS: an interrupted wipe is being finished off the main thread; the launch routes only after it.
    @State var resumingUnlinkWipe = false
    @Environment(\.scenePhase) private var scenePhase
    var uiTestStoriesEnabled: Bool { // Privacy's Stories toggle (MSGR-23.3-IOS), for ShellView+UITest's probe.
        privacy?.preferences.stories ?? false
    }

    /// `callMedia` is the app target's WebRTC peer-connection factory (MsgrCalls, iOS only, MSGR-8.3-IOS); without one
    /// a call cannot create its peer connection. `callVideo` is the same stack's video renderers (MSGR-8.4-IOS);
    /// without them a video call's tiles draw initials only.
    public init(callMedia: (any PeerConnectionFactory)? = nil, callVideo: CallVideoSurface? = nil) {
        DeliveryHub.prepareScene()
        CallMedia.install(callMedia)
        CallMedia.install(video: callVideo)
        let environment = AppEnvironment.launch
        TabBarStyle.install()
        #if DEBUG
            UITestOpenURLProbe.installIfUITestLaunch()
            UITestLaunchMode.installStaticOverrides()
        #endif
        // MSGR-32.8-IOS: an interrupted wipe finishes before anything routes — off the main thread, in `.task`
        // (`resumeUnlinkWipe`), behind a placeholder, so a large erase never blocks the first frame.
        let resuming = environment.hasPendingUnlinkWipe
        _resumingUnlinkWipe = State(initialValue: resuming)
        let route = !resuming && DeliveryHub.lifecycle.isForeground ? environment.launchState() : .unavailable
        _route = State(initialValue: route)
        if case let .registered(credential) = route {
            environment.prepareProfiles(credential: credential)
            let setup = environment.makePreKeySetup(credential: credential)
            _preKeySetup = State(initialValue: setup)
            _chatList = State(initialValue: environment.makeChatList(credential: credential))
            let live = environment.makeDelivery(credential: credential, preKeySetup: setup)
            _delivery = State(initialValue: live)
            let coordinator = environment.makeDeviceUnlink(credential: credential)
            live?.unlink = coordinator
            _unlink = State(initialValue: coordinator)
            let lock = environment.makeAppLock()
            live?.appLock = lock
            _appLock = State(initialValue: lock)
            let privacy = environment.makePrivacySettings(credential: credential, appLock: lock)
            _privacy = State(initialValue: privacy)
            _onboarding = State(initialValue: environment.makeOnboarding(credential: credential, privacy: privacy))
            environment.reconcileBlocks(credential: credential)
            environment.refreshHDDefault(credential: credential)
            let expiry = environment.makeExpiryJob()
            live?.expiryJob = expiry
            _expiryJob = State(initialValue: expiry)
            _calls = State(initialValue: environment.makeCalls(credential: credential))
            _callHistory = State(initialValue: environment.makeCallHistory())
            let stories = environment.makeStories(credential: credential)
            _stories = State(initialValue: stories)
            _storyExpiryJob = State(initialValue: environment.makeStoryExpiryJob(stories: stories))
        }
    }

    public var body: some View {
        Group {
            switch route {
            case .needsRegistration:
                unregisteredEntry { credential in // MSGR-32.2-IOS: an iPad links, a phone registers.
                    // A new account: its onboarding row is read again, never answered by the last one's memo.
                    AppEnvironment.launch.forgetOnboardingSettled()
                    installRegistration(credential)
                }
            case .unavailable where resumingUnlinkWipe:
                ProgressView().accessibilityIdentifier("launch-resuming-unlink")
            case .unavailable:
                ContentUnavailableView {
                    Label("Unlock to open msgr", systemImage: "lock")
                } description: {
                    Text("Unlock your device to continue. If it is already unlocked, try again.")
                } actions: {
                    LaunchRetryButton(action: retryLaunch).accessibilityIdentifier("launch-retry")
                }
            case .registered:
                if preKeySetup?.state == .reregisterRequired {
                    ReregisterRequiredView {
                        Task { await reregister() }
                    }
                } else if let appLock, appLock.isLocked {
                    AppLockView(controller: appLock)
                } else if let onboarding, onboarding.blocksTabs {
                    OnboardingRootView(gate: onboarding)
                } else {
                    // MSGR-8.6-IOS: a minimized call's green banner sits ABOVE the tabs (not over them), so it is on
                    // every tab and the pushed conversation without covering their headers; the tabs keep their
                    // identity (and navigation) while it comes and goes.
                    VStack(spacing: 0) { // MSGR-32.1-IOS: the call and banners wrap the adaptive root (survive a flip).
                        ActiveCallBannerSlot(calls: calls)
                        AdaptiveShellView(
                            state: shell, destinations: destinations, inAppBanner: delivery?.inAppBanner
                        )
                        .overlay(alignment: .top) {
                            if let groupJoin {
                                GroupJoinBanner(state: groupJoin) { self.groupJoin = nil }
                            } else if delivery?.state == .signedInElsewhere {
                                SignedInElsewhereBanner()
                            } else if preKeySetup?.state == .finishing {
                                FinishingSetupBanner()
                            }
                        }
                    }
                    // MSGR-19.2-IOS: the one foreground banner, inside the app-lock gate and above the tabs.
                    .modifier(InAppBannerHost(
                        delivery: delivery, calls: calls, requiresAuthentication: appLock?.requiresAuthentication
                    ))
                    .callPresentation(calls)
                    .task { await calls?.start() }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            delivery?.sceneActivity(phase == .active)
            switch phase {
            case .active:
                DeliveryHub.lifecycle.active()
                installPendingRegistration()
                retryLaunch()
                activateServices()
            case .background:
                foregroundStarted = false
                appLock?.didEnterBackground()
                delivery?.background(lifecycle: DeliveryHub.lifecycle)
                if delivery == nil {
                    DeliveryHub.lifecycle.background(close: { _ in true }, stop: {})
                }
                expiryJob?.deactivate()
                storyExpiryJob?.deactivate()
            default:
                break
            }
        }
        .onChange(of: preKeySetup?.state, initial: true) { _, state in
            if state == .reregisterRequired {
                StartupTrace.record(.preKeyReregisterRequired)
            }
        }
        .task {
            await resumeUnlinkWipe()
            wireUnlink()
            if scenePhase == .active {
                DeliveryHub.lifecycle.active()
            }
            installPendingRegistration()
            retryLaunch()
            if scenePhase == .active {
                preKeySetup?.start()
            }
            activateServices()
        }
        .modifier(ProtectedDataRecovery(onAvailable: retryLaunch))
        .onOpenURL(perform: openInviteLink)
        .menuPressInstallation()
        .overlay(alignment: .bottomTrailing) { uiTestProbe }
        .overlay(alignment: .leading) { uiTestCallProbe }
        .uiTestNotificationTap()
        .uiTestNotificationBanner()
        .environment(\.msgrBlockScreenshots, privacy?.preferences.blockScreenshots ?? true)
        .preferredColorScheme(MsgrAppearance.resolvedScheme(for: AppearanceSettingModel.shared.choice))
    }

    /// Retry only an unreadable launch, never replace a live account or interrupt registration.
    private func retryLaunch() {
        guard route == .unavailable, scenePhase == .active, !resumingUnlinkWipe else { return }
        DeliveryHub.lifecycle.active()
        let next = AppEnvironment.launch.launchState()
        if case let .registered(credential) = next {
            installRegistration(credential)
        } else {
            route = next
        }
    }

    private func installRegistration(_ credential: DeviceCredential) {
        registrationInstallation.complete(credential)
        installPendingRegistration()
    }

    private func installPendingRegistration() {
        registrationInstallation.installIfActive(
            scenePhase == .active, lifecycle: DeliveryHub.lifecycle, install: buildRegistration
        )
    }

    private func buildRegistration(_ credential: DeviceCredential) {
        let environment = AppEnvironment.launch
        environment.prepareProfiles(credential: credential)
        let setup = environment.makePreKeySetup(credential: credential)
        preKeySetup = setup
        chatList = environment.makeChatList(credential: credential)
        let live = environment.makeDelivery(credential: credential, preKeySetup: setup)
        delivery = live
        unlink = environment.makeDeviceUnlink(credential: credential)
        live?.unlink = unlink
        wireUnlink()
        let lock = environment.makeAppLock()
        live?.appLock = lock
        appLock = lock
        let settings = environment.makePrivacySettings(credential: credential, appLock: lock)
        privacy = settings
        onboarding = environment.makeOnboarding(credential: credential, privacy: settings)
        environment.reconcileBlocks(credential: credential)
        environment.refreshHDDefault(credential: credential)
        let expiry = environment.makeExpiryJob()
        live?.expiryJob = expiry
        expiryJob = expiry
        calls = environment.makeCalls(credential: credential)
        callHistory = environment.makeCallHistory()
        stories = environment.makeStories(credential: credential)
        storyExpiryJob = environment.makeStoryExpiryJob(stories: stories)
        route = .registered(credential)
        setup?.start()
        activateServices()
    }

    /// Startup, recovery and scene callbacks can coincide; activate once per background/foreground cycle.
    private func activateServices() {
        guard scenePhase == .active, case .registered = route, !foregroundStarted else { return }
        foregroundStarted = true
        DeliveryHub.lifecycle.activate(services: [
            { appLock?.willEnterForeground() },
            { preKeySetup?.rotateIfNeeded() },
            { delivery?.foreground() },
            { expiryJob?.activate() },
            { storyExpiryJob?.activate() },
        ])
    }
}

/// The registered screens' factories, kept outside the struct body so it stays within SwiftLint's type_body_length.
extension ShellView {
    /// Invite links (MSGR-6.3-IOS): `<base>/g/<linkId>` joins the group (`POST /groups/join/{linkId}`) for the
    /// registered credential; a pending answer shows "Waiting for an admin to approve". Other URLs are ignored.
    private func openInviteLink(_ url: URL) {
        let environment = AppEnvironment.launch
        guard case let .registered(credential) = route,
              let linkId = GroupInviteLink.linkId(from: url, base: environment.baseURL)
        else { return }
        groupJoin = .joining
        Task {
            groupJoin = await environment.joinGroup(linkId: linkId, credential: credential)
        }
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

    /// The Linked devices screen (MSGR-7.3-IOS) for the registered credential, tied to the Privacy screen's model so
    /// its Linked devices row follows the count; nil before registration.
    private var linkedDevicesFactory: LinkedDevicesFactory? {
        guard case let .registered(credential) = route, let privacy else { return nil }
        // MSGR-32.8-IOS: "Unlink this iPad" exists only in linked-device mode (`SettingsRowGate`), never by width.
        let thisDevice: (any ThisDeviceUnlinking)? = SettingsRowGate.showsUnlinkThisDevice(for: AccountMode.current)
            ? unlink.map { LiveThisDeviceUnlinking(unlink: $0) } : nil
        return {
            AppEnvironment.launch.makeLinkedDevices(credential: credential, privacy: privacy, thisDevice: thisDevice)
        }
    }

    /// Secure-backup setup (MSGR-9.3-IOS), tied to the Privacy screen's model so its Secure backups row follows; nil
    /// before registration. Enrollment and Back up now carry no device credential (a backup belongs to the recovery
    /// key); the account's aci only names this device's own messages inside the encrypted archive (MSGR-9.4-IOS).
    private var secureBackupsFactory: SecureBackupsFactory? {
        guard case let .registered(credential) = route, let privacy else { return nil }
        return {
            AppEnvironment.launch.makeBackupSetup(privacy: privacy, localAci: credential.aci, credential: credential)
        }
    }

    private var destinations: ShellDestinations { // MSGR-32.1-IOS: one set of destinations for both layouts.
        ShellDestinations(
            chatList: chatList, makeConversation: conversationFactory, privacy: privacy, makeUsername: usernameFactory,
            makeProfile: profileFactory, makeNotifications: notificationsFactory,
            makeLinkedDevices: linkedDevicesFactory, makeSecureBackups: secureBackupsFactory, callHistory: callHistory,
            stories: stories, cameraQR: route.cameraQR(chatList, linkedDevicesFactory, conversationFactory)
        )
    }

    /// The conversation screens for the registered credential (MSGR-4.6-IOS), or nil before registration.
    private var conversationFactory: ConversationFactory? {
        guard case let .registered(credential) = route else { return nil }
        return { conversationID in
            AppEnvironment.launch.makeConversation(conversationID: conversationID, credential: credential)
        }
    }
}
