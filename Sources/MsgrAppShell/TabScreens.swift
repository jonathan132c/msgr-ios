import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSettingsFeature
import SwiftUI

/// Builds the conversation screen's model for a conversation id (`AppEnvironment.makeConversation`).
typealias ConversationFactory = @MainActor (String) -> ConversationModel

/// Builds the Username screen's model (`AppEnvironment.makeUsername`, MSGR-4.9-IOS).
typealias UsernameFactory = @MainActor () -> UsernameModel

/// The Chats tab: the chat list (MSGR-4.5-IOS, `ChatListView`) at the root of a navigation stack whose rows (and the
/// New
/// message sheet) push the conversation screen (MSGR-4.6-IOS) with the tab bar hidden; its Back button pops it.
/// `ShellView` passes the launch's `ChatListModel` and the conversation factory, and the tab starts observing when it
/// appears. The public `init()` has neither: it renders the header and an empty list without opening any database (the
/// app-hosted `BundledFontTests` hosts it to read the rendered title's face), and a row opens nothing.
///
/// MSGR-5.7-IOS: the message-request row pushes the Message requests list (`ChatsRoute.requests`), whose rows push the
/// request's conversation like any other.
public struct ChatsView: View {
    private let model: ChatListModel?
    private let makeConversation: ConversationFactory?
    @State private var path: [ChatsRoute] = []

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
            ChatListView(model: model, onOpen: open, onOpenRequests: openRequests)
                .task {
                    model?.start()
                }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
                .navigationDestination(for: ChatsRoute.self) { route in
                    switch route {
                    case let .conversation(conversationID):
                        if let makeConversation {
                            ConversationScreen(conversationID: conversationID, makeModel: makeConversation, onBack: pop)
                        }
                    case .requests:
                        if let model {
                            RequestsScreen(makeModel: model.makeRequestsModel, onBack: pop, onOpen: open)
                        }
                    }
                }
        }
    }

    private func open(_ conversationID: String) {
        guard makeConversation != nil else { return }
        path.append(.conversation(conversationID))
    }

    private func openRequests() {
        guard model != nil else { return }
        path.append(.requests)
    }

    private func pop() {
        if !path.isEmpty {
            path.removeLast()
        }
    }
}

/// Where the Chats tab's navigation leads.
enum ChatsRoute: Hashable {
    case conversation(String)
    /// The Message requests list (MSGR-5.7-IOS).
    case requests
}

/// The pushed Message requests list (MSGR-5.7-IOS): its model is built once per push, the system bars are hidden.
private struct RequestsScreen: View {
    @State private var model: MessageRequestsModel
    private let onBack: @MainActor () -> Void
    private let onOpen: @MainActor (String) -> Void

    init(
        makeModel: @MainActor () -> MessageRequestsModel,
        onBack: @escaping @MainActor () -> Void,
        onOpen: @escaping @MainActor (String) -> Void
    ) {
        _model = State(initialValue: makeModel())
        self.onBack = onBack
        self.onOpen = onOpen
    }

    var body: some View {
        MessageRequestsView(model: model, onBack: onBack, onOpen: onOpen)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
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

/// The Settings tab: its title and a Privacy row (at least 44 pt) that pushes the Privacy screen (MSGR-4.8-IOS) with
/// the navigation and tab bars hidden, as the artboard draws it edge to edge; its Back button pops it. `ShellView`
/// passes the registered device's `PrivacySettingsModel` and the Username screen factory: Privacy's Username row pushes
/// the Username screen (MSGR-4.9-IOS) the same way. The public `init()` has neither — it renders the title and the
/// row (the app-hosted tests host it) and the row opens nothing. The rest of the settings list lands with the account
/// tickets.
public struct SettingsView: View {
    private let privacy: PrivacySettingsModel?
    private let makeUsername: UsernameFactory?
    @State private var path: [SettingsRoute] = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init() {
        privacy = nil
        makeUsername = nil
    }

    init(privacy: PrivacySettingsModel?, makeUsername: UsernameFactory? = nil) {
        self.privacy = privacy
        self.makeUsername = makeUsername
    }

    public var body: some View {
        NavigationStack(path: $path) {
            VStack(alignment: .leading, spacing: 0) {
                MsgrScreenTitle(text: "Settings", identifier: "title-settings")
                    .frame(minHeight: MsgrMetric.headerHeight, alignment: .leading)
                    .padding(.horizontal, MsgrMetric.screenPadding)
                Button {
                    if privacy != nil {
                        path.append(.privacy)
                    }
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
                .navigationDestination(for: SettingsRoute.self) { route in
                    switch route {
                    case .privacy:
                        if let privacy {
                            PrivacySettingsView(
                                model: privacy,
                                onBack: pop,
                                onOpenUsername: {
                                    if makeUsername != nil {
                                        path.append(.username)
                                    }
                                },
                                onOpenDefaultTimer: { path.append(.defaultTimer) }
                            )
                            #if os(iOS)
                            .toolbar(.hidden, for: .navigationBar)
                            .toolbar(.hidden, for: .tabBar)
                            #endif
                            .navigationBarBackButtonHidden(true)
                        }
                    case .username:
                        if let makeUsername {
                            UsernameScreen(makeModel: makeUsername, onBack: pop)
                        }
                    case .defaultTimer:
                        if let privacy {
                            DefaultTimerScreen(privacy: privacy, onBack: pop)
                        }
                    }
                }
        }
    }
}

extension SettingsView {
    private func pop() {
        if !path.isEmpty {
            path.removeLast()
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
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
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
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
    }
}

/// Where the Settings tab's rows lead.
enum SettingsRoute: Hashable {
    case privacy
    /// Privacy's Username row (MSGR-4.9-IOS).
    case username
    /// Privacy's Default timer for new chats row (MSGR-5.3-IOS).
    case defaultTimer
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
