import MsgrDesign
import SwiftUI

/// The app shell's root view: the four-tab navigation the Main artboard's bottom bar shows
/// (design/msgr/Main.dc.html) — Chats, Calls, Stories, Settings, in that order, Chats selected at launch.
///
/// Creating it runs the launch checks once (`AppEnvironment.launch`: a non-https `MSGR_BASE_URL` is a fatal
/// error) and installs the tab bar style. The selected tab tints `MsgrColor.accent`, unselected tabs
/// `MsgrColor.muted`; the system tab bar keeps every item at least `MsgrMetric.minHitTarget` tall.
public struct ShellView: View {
    @State private var selection: MsgrTab = .chats

    public init() {
        _ = AppEnvironment.launch
        TabBarStyle.install()
    }

    public var body: some View {
        TabView(selection: $selection) {
            ForEach(MsgrTab.allCases) { tab in
                tab.screen
                    .background(TabBarIdentifiers())
                    .tabItem {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                    .tag(tab)
            }
        }
        .tint(MsgrColor.accent)
        .preferredColorScheme(.dark)
    }
}

/// The bottom bar's tabs, in the design's order. `accessibilityIdentifier` is stable for UI tests; it reaches
/// the tab bar buttons through `TabBarIdentifiers`, not through the `.tabItem` label.
enum MsgrTab: String, CaseIterable, Identifiable, Sendable {
    case chats
    case calls
    case stories
    case settings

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
    var screen: some View {
        switch self {
        case .chats: ChatsView()
        case .calls: CallsView()
        case .stories: StoriesView()
        case .settings: SettingsView()
        }
    }
}
