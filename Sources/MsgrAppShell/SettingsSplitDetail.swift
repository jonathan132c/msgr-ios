import MsgrDesign
import SwiftUI

/// The Settings split's detail column (MSGR-32.7-IOS): a NavigationStack over `ShellState.settingsDetailPath` whose
/// root is the selected page's EXISTING phone screen (`SettingsRouteScreen`, the same views over the same models the
/// compact `SettingsView` shows), padded as the artboard's `main` is (12 / 56 / 20 / 56 on `--bg`). Appearance has no
/// screen of its own on the phone — its control sits below the Settings rows — so it shows the artboard's 28 pt page
/// title over that same `SettingsAppearanceGroup`.
///
/// A root's Back leaves the page it is on: Privacy's "Back to chats" leaves Settings (the list's "< Chats"), every
/// other screen's "Back to settings" selects Privacy again. The root is keyed by the page, so choosing another page
/// rebuilds only this column and each screen's model is built once per selection, as on the phone.
struct SettingsSplitDetail: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations

    var body: some View {
        NavigationStack(path: $state.settingsDetailPath) {
            root
                .id(state.settingsPage)
                .navigationDestination(for: SettingsRoute.self) { route in
                    Self.routeScreen(
                        route,
                        destinations: destinations,
                        push: { state.settingsDetailPath.append($0) },
                        pop: { _ = state.settingsDetailPath.popLast() }
                    )
                }
        }
        .padding(SettingsSplitStyle.detailPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-split-detail")
    }

    @ViewBuilder private var root: some View {
        if state.settingsPage == .appearance {
            appearancePage
        } else if let route = state.settingsPage.route {
            Self.routeScreen(
                route,
                destinations: destinations,
                push: { state.settingsDetailPath.append($0) },
                pop: rootBack
            )
        }
    }

    private var appearancePage: some View {
        VStack(alignment: .leading, spacing: SettingsSplitStyle.detailGap) {
            Text(SettingsPage.appearance.title)
                .font(SettingsSplitStyle.pageTitleFont)
                .tracking(SettingsSplitStyle.pageTitleTracking)
                .foregroundStyle(SettingsSplitStyle.titleInk)
                .padding(SettingsSplitStyle.pageTitlePadding)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-appearance")
            SettingsAppearanceGroup(model: AppearanceSettingModel.shared)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The Back of the page's own screen (see the type's note).
    private func rootBack() {
        if state.settingsPage == .privacy {
            state.leaveSettings()
        } else {
            state.selectSettingsPage(.privacy)
        }
    }

    /// The ONE place the split builds a route's screen: over `destinations`' own models and factories — the Privacy
    /// model is `destinations.privacy`, the instance the compact `SettingsView` receives, never a second one.
    static func routeScreen(
        _ route: SettingsRoute,
        destinations: ShellDestinations,
        push: @escaping @MainActor (SettingsRoute) -> Void,
        pop: @escaping @MainActor () -> Void
    ) -> SettingsRouteScreen {
        SettingsRouteScreen(
            route: route,
            privacy: destinations.privacy,
            makeUsername: destinations.makeUsername,
            makeProfile: destinations.makeProfile,
            makeNotifications: destinations.makeNotifications,
            makeLinkedDevices: destinations.makeLinkedDevices,
            makeSecureBackups: destinations.makeSecureBackups,
            push: push,
            pop: pop
        )
    }
}

extension SettingsPage {
    /// The route of the page's existing phone screen; nil for Appearance (its own page) and the pages without one.
    var route: SettingsRoute? {
        switch self {
        case .profile: .profile
        case .linkedDevices: .linkedDevices
        case .notifications: .notifications
        case .privacy: .privacy
        case .secureBackups: .secureBackups
        case .appearance, .account, .chats, .stories, .dataAndStorage, .help: nil
        }
    }
}
