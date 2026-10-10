import MsgrChatsFeature
import MsgrDesign
import SwiftUI

/// The Chats tab: the chat list (MSGR-4.5-IOS, `ChatListView`). `ShellView` passes the launch's `ChatListModel` and the
/// tab starts observing it when it appears. The public `init()` has no model: it renders the header and an empty list
/// without opening any database (the app-hosted `BundledFontTests` hosts it to read the rendered title's face).
public struct ChatsView: View {
    private let model: ChatListModel?

    public init() {
        model = nil
    }

    init(model: ChatListModel?) {
        self.model = model
    }

    public var body: some View {
        ChatListView(model: model)
            .task {
                model?.start()
            }
    }
}

/// The Calls tab. Placeholder until MSGR-8.3-IOS lands calling.
public struct CallsView: View {
    public init() {}

    public var body: some View {
        PlaceholderScreen(title: "Calls", identifier: "calls")
    }
}

/// The Stories tab. Placeholder until the MSGR-10.4-XREPO spike decides stories.
public struct StoriesView: View {
    public init() {}

    public var body: some View {
        PlaceholderScreen(title: "Stories", identifier: "stories")
    }
}

/// The Settings tab: its title and a Privacy row (at least 44 pt) leading to the privacy settings. The rest of the
/// settings list lands with the account tickets.
public struct SettingsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                MsgrScreenTitle(text: "Settings", identifier: "title-settings")
                    .frame(minHeight: MsgrMetric.headerHeight, alignment: .leading)
                    .padding(.horizontal, MsgrMetric.screenPadding)
                NavigationLink {
                    PrivacySettingsPlaceholder()
                } label: {
                    HStack {
                        Text("Privacy")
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
                    .background(
                        MsgrColor.surface,
                        in: RoundedRectangle(cornerRadius: MsgrMetric.requestRowCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-row-privacy")
                .padding(.horizontal, MsgrMetric.requestRowInset)
                .padding(.top, MsgrMetric.sectionSpacing)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MsgrColor.background.ignoresSafeArea())
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
        }
    }
}

/// Where the Settings tab's Privacy row leads. Placeholder: MSGR-4.8-IOS replaces it with the privacy settings
/// (screen-capture blocking, read receipts, …).
struct PrivacySettingsPlaceholder: View {
    var body: some View {
        PlaceholderScreen(title: "Privacy", identifier: "privacy")
    }
}

/// A tab's placeholder: its title in the display face at the artboard's header position, on the background.
struct PlaceholderScreen: View {
    let title: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MsgrScreenTitle(text: title, identifier: "title-\(identifier)")
                .frame(minHeight: MsgrMetric.headerHeight, alignment: .leading)
                .padding(.horizontal, MsgrMetric.screenPadding)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MsgrColor.background.ignoresSafeArea())
    }
}
