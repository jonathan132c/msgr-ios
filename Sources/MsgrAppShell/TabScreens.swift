import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import SwiftUI

/// Builds the conversation screen's model for a conversation id (`AppEnvironment.makeConversation`).
typealias ConversationFactory = @MainActor (String) -> ConversationModel

/// The Chats tab: the chat list (MSGR-4.5-IOS, `ChatListView`) at the root of a navigation stack whose rows (and the
/// New
/// message sheet) push the conversation screen (MSGR-4.6-IOS) with the tab bar hidden; its Back button pops it.
/// `ShellView` passes the launch's `ChatListModel` and the conversation factory, and the tab starts observing when it
/// appears. The public `init()` has neither: it renders the header and an empty list without opening any database (the
/// app-hosted `BundledFontTests` hosts it to read the rendered title's face), and a row opens nothing.
public struct ChatsView: View {
    private let model: ChatListModel?
    private let makeConversation: ConversationFactory?
    @State private var path: [String] = []

    public init() {
        model = nil
        makeConversation = nil
    }

    init(model: ChatListModel?, makeConversation: ConversationFactory?) {
        self.model = model
        self.makeConversation = makeConversation
    }

    public var body: some View {
        NavigationStack(path: $path) {
            ChatListView(model: model, onOpen: open)
                .task {
                    model?.start()
                }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
                .navigationDestination(for: String.self) { conversationID in
                    if let makeConversation {
                        ConversationScreen(conversationID: conversationID, makeModel: makeConversation) {
                            if !path.isEmpty {
                                path.removeLast()
                            }
                        }
                    }
                }
        }
    }

    private func open(_ conversationID: String) {
        guard makeConversation != nil else { return }
        path.append(conversationID)
    }
}

/// One pushed conversation: its model is built once per push (held in `@State`), and the system navigation and tab
/// bars are hidden so the screen draws its own header edge to edge, as the artboard does.
private struct ConversationScreen: View {
    @State private var model: ConversationModel
    private let onBack: @MainActor () -> Void

    init(conversationID: String, makeModel: ConversationFactory, onBack: @escaping @MainActor () -> Void) {
        _model = State(initialValue: makeModel(conversationID))
        self.onBack = onBack
    }

    var body: some View {
        ConversationView(model: model, onBack: onBack)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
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
