import MsgrConversationFeature
import MsgrDesign
import MsgrSettingsFeature
import SwiftUI

/// The Settings tab: its title and three rows (each at least 44 pt) that push their screens with the navigation and
/// tab bars hidden, as the artboards draw them edge to edge; each screen's Back button pops it. Profile (MSGR-2.9-IOS)
/// edits the private profile, Notifications (MSGR-2.9-IOS) shows the real notification permission and offers the
/// prompt or the Settings app, and Privacy (MSGR-4.8-IOS) pushes the Privacy screen, whose Username row pushes the
/// Username screen (MSGR-4.9-IOS), whose Default timer for new chats row pushes the Disappearing messages list
/// (MSGR-5.3-IOS), whose Linked devices row pushes the Linked devices screen (MSGR-7.3-IOS) and whose Secure backups
/// row pushes recovery-key setup (MSGR-9.3-IOS). `ShellView` passes the registered device's models and factories. The
/// public `init()` has none — it renders the title and the rows (the app-hosted tests host it) and the rows open
/// nothing. Below the rows sits the Appearance control (MSGR-25.1-IOS, `SettingsAppearanceGroup`): System, Light and
/// Dark over the shell's `AppearanceSettingModel`; without one it shows System selected.
public struct SettingsView: View {
    private let privacy: PrivacySettingsModel?
    private let appearance: AppearanceSettingModel?
    private let makeUsername: UsernameFactory?
    private let makeProfile: ProfileFactory?
    private let makeNotifications: NotificationsFactory?
    private let makeLinkedDevices: LinkedDevicesFactory?
    private let makeSecureBackups: SecureBackupsFactory?
    /// Owned by `MainTabView` (MSGR-23.3-IOS): turning Stories off or on changes the tab set, which rebuilds the
    /// TabView, so a tab-local `@State` path would drop the Privacy screen the switch was flipped on.
    @Binding private var path: [SettingsRoute]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init() {
        privacy = nil
        makeUsername = nil
        makeProfile = nil
        makeNotifications = nil
        makeLinkedDevices = nil
        makeSecureBackups = nil
        appearance = nil
        _path = .constant([])
    }

    init(
        privacy: PrivacySettingsModel?,
        makeUsername: UsernameFactory? = nil,
        makeProfile: ProfileFactory? = nil,
        makeNotifications: NotificationsFactory? = nil,
        makeLinkedDevices: LinkedDevicesFactory? = nil,
        makeSecureBackups: SecureBackupsFactory? = nil,
        appearance: AppearanceSettingModel? = nil,
        path: Binding<[SettingsRoute]> = .constant([])
    ) {
        self.privacy = privacy
        self.appearance = appearance
        self.makeUsername = makeUsername
        self.makeProfile = makeProfile
        self.makeNotifications = makeNotifications
        self.makeLinkedDevices = makeLinkedDevices
        self.makeSecureBackups = makeSecureBackups
        _path = path
    }

    public var body: some View {
        NavigationStack(path: $path) {
            VStack(alignment: .leading, spacing: MsgrMetric.sectionSpacing) {
                MsgrScreenTitle(text: "Settings", identifier: "title-settings")
                    .frame(minHeight: MsgrMetric.headerHeight, alignment: .leading)
                    .padding(.horizontal, MsgrMetric.screenPadding)
                row("Profile", identifier: "settings-row-profile", opens: makeProfile == nil ? nil : .profile)
                row(
                    "Notifications",
                    identifier: "settings-row-notifications",
                    opens: makeNotifications == nil ? nil : .notifications
                )
                row("Privacy", identifier: "settings-row-privacy", opens: privacy == nil ? nil : .privacy)
                SettingsAppearanceGroup(model: appearance)
                    .padding(.horizontal, MsgrMetric.requestRowInset)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MsgrColor.background.ignoresSafeArea())
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
                .navigationDestination(for: SettingsRoute.self) { route in
                    SettingsRouteScreen(
                        route: route,
                        privacy: privacy,
                        makeUsername: makeUsername,
                        makeProfile: makeProfile,
                        makeNotifications: makeNotifications,
                        makeLinkedDevices: makeLinkedDevices,
                        makeSecureBackups: makeSecureBackups,
                        push: { path.append($0) },
                        pop: pop
                    )
                }
        }
    }

    private func row(_ title: String, identifier: String, opens route: SettingsRoute?) -> some View {
        Button {
            if let route {
                path.append(route)
            }
        } label: {
            HStack {
                Text(title)
                    .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
                    .foregroundStyle(MsgrColor.text)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .resizable()
                    .scaledToFit()
                    .frame(height: MsgrMetric.chevronSize)
                    .foregroundStyle(MsgrColor.muted)
            }
            .padding(.horizontal, MsgrMetric.screenPadding)
            .frame(minHeight: MsgrMetric.minHitTarget)
            .msgrPressFill(
                MsgrColor.surface,
                in: RoundedRectangle(cornerRadius: MsgrMetric.requestRowCornerRadius, style: .continuous),
                traceID: identifier
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(identifier)
        .padding(.horizontal, MsgrMetric.requestRowInset)
    }

    /// The Privacy model this screen was built with (MSGR-32.7-IOS: the witness that the regular-width split shows the
    /// SAME model, never a second one over the same store).
    var privacyModel: PrivacySettingsModel? {
        privacy
    }

    private func pop() {
        if !path.isEmpty {
            path.removeLast()
        }
    }
}

/// The screen a `SettingsRoute` shows, shared by the compact Settings stack and the regular-width Settings split's
/// detail column (MSGR-32.7-IOS): the same views over the same models, only `push` and `pop` differ. The compact stack
/// appends to and pops its path; the split's detail does the same on its own path, or leaves the page from a root.
/// Privacy (MSGR-4.8-IOS) pushes Username (MSGR-4.9-IOS), the Disappearing messages list (MSGR-5.3-IOS), Linked
/// devices (MSGR-7.3-IOS) and recovery-key setup (MSGR-9.3-IOS); a row whose factory is absent opens nothing.
struct SettingsRouteScreen: View {
    let route: SettingsRoute
    let privacy: PrivacySettingsModel?
    let makeUsername: UsernameFactory?
    let makeProfile: ProfileFactory?
    let makeNotifications: NotificationsFactory?
    let makeLinkedDevices: LinkedDevicesFactory?
    let makeSecureBackups: SecureBackupsFactory?
    let push: @MainActor (SettingsRoute) -> Void
    let pop: @MainActor () -> Void

    var body: some View {
        switch route {
        case .privacy:
            privacyScreen
        case .username, .defaultTimer, .linkedDevices, .secureBackups:
            privacyChild
        case .profile:
            if let makeProfile {
                ProfileScreen(makeModel: makeProfile, onBack: pop)
            }
        case .notifications:
            if let makeNotifications {
                NotificationsScreen(makeModel: makeNotifications, onBack: pop)
            }
        }
    }

    @ViewBuilder
    private var privacyScreen: some View {
        if let privacy {
            PrivacySettingsView(
                model: privacy,
                onBack: pop,
                onOpenUsername: {
                    if makeUsername != nil {
                        push(.username)
                    }
                },
                onOpenDefaultTimer: { push(.defaultTimer) },
                onOpenLinkedDevices: {
                    if makeLinkedDevices != nil {
                        push(.linkedDevices)
                    }
                },
                onOpenSecureBackups: {
                    if makeSecureBackups != nil {
                        push(.secureBackups)
                    }
                }
            )
            .pushedEdgeToEdge()
        }
    }

    /// The screens Privacy's rows push, and the Linked devices / Secure backups pages' own roots in the split.
    @ViewBuilder
    private var privacyChild: some View {
        switch route {
        case .username:
            if let makeUsername {
                UsernameScreen(makeModel: makeUsername, onBack: pop)
            }
        case .defaultTimer:
            if let privacy {
                DefaultTimerScreen(privacy: privacy, onBack: pop)
            }
        case .linkedDevices:
            if let makeLinkedDevices {
                LinkedDevicesScreen(makeModel: makeLinkedDevices, onBack: pop)
            }
        case .secureBackups:
            // MSGR-32.15-IOS: the account mode, through the builder, decides which screen exists. A linked device
            // never reaches `makeSecureBackups`, so no recovery key, setup or restore is ever built there.
            if let privacy, SettingsRowBuilder.secureBackupsSurface(in: privacy.accountMode) == .phoneStatusReadOnly {
                LinkedBackupStatusScreen(onBack: pop)
            } else if let makeSecureBackups {
                SecureBackupsScreen(makeModel: makeSecureBackups, onBack: pop)
            }
        default:
            EmptyView()
        }
    }
}

/// One pushed Username screen (MSGR-4.9-IOS): its model is built once per push (held in `@State`), and the system
/// navigation and tab bars are hidden so the screen draws its own header, as the artboard does; Back pops it.
private struct UsernameScreen: View {
    @State private var model: UsernameModel
    private let onBack: @MainActor () -> Void

    init(makeModel: UsernameFactory, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: makeModel())
        self.onBack = onBack
    }

    var body: some View {
        UsernameView(model: model, onBack: onBack)
            .pushedEdgeToEdge()
    }
}

/// Privacy's Default timer for new chats (MSGR-5.3-IOS): the conversation feature's Disappearing messages list, its
/// model built once per push from the stored `defaultTimerSeconds` and saving through the Privacy model (and so the
/// shared preferences cache and the encrypted store). Bars hidden, Back pops it.
private struct DefaultTimerScreen: View {
    @State private var model: TimerModel
    private let onBack: @MainActor () -> Void

    init(privacy: PrivacySettingsModel, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: Self.makeModel(privacy: privacy))
        self.onBack = onBack
    }

    /// The Timer screen's model in preference mode.
    static func makeModel(privacy: PrivacySettingsModel) -> TimerModel {
        TimerModel(
            selectedSeconds: privacy.preferences.defaultTimerSeconds,
            backLabel: TimerPresenter.backToPrivacy
        ) { seconds in
            try await privacy.setDefaultTimer(seconds)
        }
    }

    var body: some View {
        TimerScreenView(model: model, onBack: onBack)
            .pushedEdgeToEdge()
    }
}

/// One pushed Profile screen (MSGR-2.9-IOS), its model built once per push.
private struct ProfileScreen: View {
    @State private var model: ProfileModel
    private let onBack: @MainActor () -> Void

    init(makeModel: ProfileFactory, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: makeModel())
        self.onBack = onBack
    }

    var body: some View {
        ProfileView(model: model, onBack: onBack)
            .pushedEdgeToEdge()
    }
}

/// One pushed Notifications screen (MSGR-2.9-IOS), its model built once per push.
private struct NotificationsScreen: View {
    @State private var model: NotificationSetupModel?
    private let onBack: @MainActor () -> Void

    init(makeModel: NotificationsFactory, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: makeModel())
        self.onBack = onBack
    }

    var body: some View {
        if let model {
            NotificationSetupView(model: model, onBack: onBack)
                .pushedEdgeToEdge()
        }
    }
}

/// One pushed Linked devices screen (MSGR-7.3-IOS): its model is built once per push (held in `@State`), bars hidden
/// so the screen draws its own header; Back pops it. The scanner it presents registers itself as the sensitive
/// `.deviceLinking` screen. A DEBUG UI-test launch pins the rows' clock to the fixture's; with the history fixture
/// (MSGR-7.6-IOS) it also carries the invisible `UITestHistoryProbeView` in the header's empty trailing corner.
private struct LinkedDevicesScreen: View {
    @State private var model: LinkedDevicesModel
    private let onBack: @MainActor () -> Void

    init(makeModel: LinkedDevicesFactory, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: makeModel())
        self.onBack = onBack
    }

    var body: some View {
        LinkedDevicesView(model: model, onBack: onBack, now: Self.now)
            .pushedEdgeToEdge()
        #if DEBUG
            .overlay(alignment: .topTrailing) {
                if UITestHistoryTransfer.isActive() {
                    UITestHistoryProbeView(model: model)
                }
            }
        #endif
    }

    private static func now() -> Date {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return PrivacySettingsFixture.now
            }
        #endif
        return Date()
    }
}

/// One pushed secure-backup setup (MSGR-9.3-IOS): its model — and so the recovery key it shows — is built once per
/// push (held in `@State`) and released when the screen is popped; bars hidden, Back pops it. The view registers itself
/// as the sensitive `.recoveryKey` screen.
private struct SecureBackupsScreen: View {
    @State private var model: BackupSetupModel
    private let onBack: @MainActor () -> Void

    init(makeModel: SecureBackupsFactory, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: makeModel())
        self.onBack = onBack
    }

    var body: some View {
        BackupSetupView(model: model, onBack: onBack)
            .pushedEdgeToEdge()
        #if DEBUG
            .overlay(alignment: .topLeading) {
                if UITestBackupPaidFixture.isActive {
                    UITestBackupPaidProbeView(isWorking: model.backupNow?.isWorking ?? false)
                }
            }
        #endif
    }
}

/// Where the Settings tab's rows lead.
enum SettingsRoute: Hashable {
    case privacy
    /// Privacy's Username row (MSGR-4.9-IOS).
    case username
    /// Privacy's Default timer for new chats row (MSGR-5.3-IOS).
    case defaultTimer
    /// MSGR-2.9-IOS.
    case profile
    /// MSGR-2.9-IOS.
    case notifications
    /// Privacy's Linked devices row (MSGR-7.3-IOS).
    case linkedDevices
    /// Privacy's Secure backups row (MSGR-9.3-IOS).
    case secureBackups
}

extension View {
    /// A pushed settings screen draws its own header: the system navigation and tab bars are hidden.
    func pushedEdgeToEdge() -> some View {
        self
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
    }
}
