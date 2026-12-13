import MsgrChatsFeature
import MsgrSettingsFeature
import MsgrStoriesFeature
import SwiftUI

/// The registered shell's adaptive root (MSGR-32.1-IOS): the compact `MainTabView` (four tabs) or the regular
/// `SplitShellView` (the 248 pt sidebar, the content column and the detail column), both over the ONE `ShellState`.
/// While Settings is selected the regular layout is instead the full-window two-column `SettingsSplitView`
/// (MSGR-32.7-IOS, design/msgr/iPadSettings.dc.html); the compact layout is unchanged.
///
/// One rule for layout everywhere: regular vs compact is decided ONLY by `@Environment(\.horizontalSizeClass)` — never
/// by `UIDevice.current.userInterfaceIdiom`, the model name or the screen size (`scripts/ci/layout_idiom.py` fails the
/// gate on the idiom). An iPad in Split View or Slide Over can be compact; an iPhone Duo is compact folded and regular
/// unfolded. The layout follows the environment's size class on every platform, macOS included (where the SwiftPM
/// modules also build and `swift test` hosts the shell at the Duo's sizes with the size class overridden in the
/// environment; its default there is regular).
///
/// `ShellRouting` is applied here, outside the switch, so every external route is handled once whichever layout shows;
/// the state is published in the environment for the conversation screen's draft mirror.
struct AdaptiveShellView: View {
    @Bindable var state: ShellState
    let destinations: ShellDestinations
    var inAppBanner: InAppBannerModel?
    /// Whether external routes (notification taps, shares, Go to chat) drive the state; the app always passes true,
    /// the app-hosted layout tests false, so they never reach the host app's store.
    var routesExternalEvents = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        if routesExternalEvents {
            layout
                .environment(state)
                .modifier(ShellRouting(
                    state: state,
                    makeConversation: destinations.makeConversation,
                    privacy: destinations.privacy,
                    stories: destinations.stories
                ))
        } else {
            layout
                .environment(state)
        }
    }

    /// The layout under the one in-app banner visibility rule (MSGR-32.10-IOS), applied here, outside the switch, so
    /// it holds at either width and with the external routes on or off.
    private var layout: some View {
        layoutSwitch
            .modifier(InAppBannerVisibilitySync(state: state, inAppBanner: inAppBanner))
    }

    @ViewBuilder
    private var layoutSwitch: some View {
        if horizontalSizeClass == .regular {
            SplitShellView(state: state, destinations: destinations)
        } else {
            MainTabView(state: state, destinations: destinations)
        }
    }
}

/// The registered shell's destination screens and the factories they open, shared by both layouts so the tab bar and
/// the sidebar show the same four destinations over the same models (MSGR-32.1-IOS). `ShellView` fills it in its
/// registered branch; each nil member renders that screen's empty state, as before.
@MainActor
struct ShellDestinations {
    var chatList: ChatListModel?
    var makeConversation: ConversationFactory?
    var privacy: PrivacySettingsModel?
    var makeUsername: UsernameFactory?
    /// The Profile and Notifications screens (MSGR-2.9-IOS); nil opens nothing.
    var makeProfile: ProfileFactory?
    var makeNotifications: NotificationsFactory?
    var makeLinkedDevices: LinkedDevicesFactory?
    /// Secure-backup setup (MSGR-9.3-IOS, `AppEnvironment.makeBackupSetup`); nil opens nothing.
    var makeSecureBackups: SecureBackupsFactory?
    /// The Calls tab's call history (MSGR-8.8-IOS); nil shows the empty state.
    var callHistory: CallHistoryModel?
    var stories: StoriesModel?
    /// The camera's QR actions (MSGR-31.12-IOS, `AppEnvironment.makeCameraQR`); nil opens nothing from a chip.
    var cameraQR: CameraQRActions?
    /// The account behaviour the sidebar's linked-device footer follows (MSGR-32.12-IOS). nil — the app, always —
    /// means this device's own `AccountMode.current`, so `AccountMode.swift` stays the one place the idiom is read; a
    /// hosted test injects `.pad` or `.phone` here instead of a launch argument.
    var accountMode: AccountMode?
    /// The hardware-keyboard signal the regular layout publishes (MSGR-32.3-IOS). nil — the app, always — means the
    /// live GameController monitor (`HardwareKeyboardMonitor.live()`); a hosted test injects one with a fake probe.
    var hardwareKeyboard: HardwareKeyboardMonitor?

    /// The destinations in the design's order; Stories only while Privacy's Stories switch is on (MSGR-23.3-IOS).
    var visibleTabs: [MsgrTab] {
        MsgrTab.visible(storiesEnabled: privacy?.preferences.stories ?? true)
    }

    /// `tab`'s screen over the shared state's navigation paths.
    func screen(_ tab: MsgrTab, state: ShellState, showsConversationInDetail: Bool = false) -> some View {
        @Bindable var state = state
        return tab.screen(
            chatList: chatList,
            chatPath: $state.chatPath,
            settingsPath: $state.settingsPath,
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
            showsConversationInDetail: showsConversationInDetail,
            onConversationVisibility: state.conversationVisibility
        )
    }
}

#if DEBUG
    /// Which layout the adaptive shell drew, with the state instance it read and, for the regular layout, the sidebar's
    /// measured frame — the app-hosted AdaptiveShellTests' witness (MSGR-32.1-IOS). Nothing reads it in the app.
    @MainActor
    enum AdaptiveShellProbe {
        enum Layout: Equatable {
            case compact
            case regular
        }

        /// Called with each layout that appeared and the `ShellState` it reads.
        static var onLayout: ((Layout, ShellState) -> Void)?
        /// Called with the sidebar column's laid-out frame (window coordinates) whenever it changes.
        static var onSidebarFrame: ((CGRect) -> Void)?
        /// Called with each sidebar destination row's identifier and laid-out frame whenever it changes.
        static var onSidebarRow: ((String, CGRect) -> Void)?

        /// The regular layout's other measured parts (MSGR-32.11-IOS), plus the compact layout's tab view.
        enum Element: Hashable {
            case contentColumn
            case detailColumn
            case detailPlaceholder
            case toggle
            case tabView
            /// An open conversation screen, in whichever column shows it.
            case conversation
        }

        /// Called with each `Element`'s laid-out frame (window coordinates) whenever it changes.
        static var onFrame: ((Element, CGRect) -> Void)?

        static func recordFrame(_ element: Element, _ frame: CGRect) {
            onFrame?(element, frame)
        }

        static func record(_ layout: Layout, state: ShellState) {
            onLayout?(layout, state)
        }

        static func recordSidebar(_ frame: CGRect) {
            onSidebarFrame?(frame)
        }

        static func recordRow(_ identifier: String, frame: CGRect) {
            onSidebarRow?(identifier, frame)
        }
    }

    extension View {
        /// Reports this view's laid-out frame (window coordinates) to `AdaptiveShellProbe` (MSGR-32.11-IOS).
        func adaptiveFrameProbe(_ element: AdaptiveShellProbe.Element) -> some View {
            onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .global)
            } action: { frame in
                AdaptiveShellProbe.recordFrame(element, frame)
            }
        }
    }
#endif

#if DEBUG
    extension View {
        /// Reports an open conversation screen's frame to `AdaptiveShellProbe` (MSGR-32.11-IOS).
        func conversationFrameProbe() -> some View {
            adaptiveFrameProbe(.conversation)
        }
    }
#else
    extension View {
        /// Release: no probe.
        func conversationFrameProbe() -> Self {
            self
        }
    }
#endif
