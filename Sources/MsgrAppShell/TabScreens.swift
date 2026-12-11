import MsgrCameraFeature
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrSettingsFeature
import MsgrStoriesFeature
import SwiftUI

/// Builds the conversation screen's model for a conversation id (`AppEnvironment.makeConversation`).
typealias ConversationFactory = @MainActor (String) -> ConversationModel

/// Builds the Username screen's model (`AppEnvironment.makeUsername`, MSGR-4.9-IOS).
typealias UsernameFactory = @MainActor () -> UsernameModel

/// Builds the Profile screen's model (`AppEnvironment.makeProfile`, MSGR-2.9-IOS).
typealias ProfileFactory = @MainActor () -> ProfileModel

/// Builds the Notifications screen's model (`AppEnvironment.makeNotificationSetup`, MSGR-2.9-IOS); nil where there is
/// no notification center.
typealias NotificationsFactory = @MainActor () -> NotificationSetupModel?

/// Builds the Linked devices screen's model (`AppEnvironment.makeLinkedDevices`, MSGR-7.3-IOS).
typealias LinkedDevicesFactory = @MainActor () -> LinkedDevicesModel

/// The Chats tab: the chat list (MSGR-4.5-IOS, `ChatListView`) at the root of a navigation stack whose rows (and the
/// New
/// message sheet) push the conversation screen (MSGR-4.6-IOS) with the tab bar hidden; its Back button pops it.
/// `ShellView` passes the launch's `ChatListModel` and the conversation factory, and the tab starts observing when it
/// appears. The public `init()` has neither: it renders the header and an empty list without opening any database (the
/// app-hosted `BundledFontTests` hosts it to read the rendered title's face), and a row opens nothing.
///
/// MSGR-5.7-IOS: the message-request row pushes the Message requests list (`ChatsRoute.requests`), whose rows push the
/// request's conversation like any other. MSGR-4.18-IOS: the chip row's Edit folders button pushes the Chat folders
/// screen (`ChatsRoute.folders`).
public struct ChatsView: View {
    private let model: ChatListModel?
    private let makeConversation: ConversationFactory?
    private let onConversationVisibility: @MainActor (String, Bool) -> Void
    /// Owned by `MainTabView`, so a notification tap (MSGR-2.9-IOS `NotificationRoute`) can open a conversation.
    @Binding private var path: [ChatsRoute]
    private let showsConversationInDetail: Bool
    /// MSGR-31.2-IOS: the open camera sheet, or nil.
    @State private var camera: CameraSession?
    /// MSGR-31.12-IOS: the camera's QR actions (nil: chips show, but a tap opens nothing).
    private let cameraQR: CameraQRActions?
    /// MSGR-31.12-IOS: the conversation a scanned username's profile asked for, pushed once the camera has gone.
    @State private var conversationAfterCamera: String?
    @State private var cameraMediaSends = CameraMediaSends()
    private let stories: StoriesModel?
    @State private var photoComposer: StoryComposerModel?
    @State private var openPhotosAfterCamera = false

    public init() {
        model = nil
        makeConversation = nil
        onConversationVisibility = { _, _ in }
        _path = .constant([])
        showsConversationInDetail = false
        cameraQR = nil
        stories = nil
    }

    init(
        model: ChatListModel?, makeConversation: ConversationFactory?, path: Binding<[ChatsRoute]> = .constant([]),
        cameraQR: CameraQRActions? = nil, stories: StoriesModel? = nil, showsConversationInDetail: Bool = false,
        onConversationVisibility: @escaping @MainActor (String, Bool) -> Void = { _, _ in }
    ) {
        self.model = model
        self.makeConversation = makeConversation
        self.onConversationVisibility = onConversationVisibility
        self.cameraQR = cameraQR
        self.stories = stories
        _path = path
        self.showsConversationInDetail = showsConversationInDetail
    }

    public var body: some View {
        NavigationStack(path: contentPath) {
            ChatListView(
                model: model, onOpen: open, onOpenRequests: openRequests, onEditFolders: openFolders,
                onCamera: { openCamera() }, onPhotos: openPhotos
            )
            .overlay(alignment: .bottom) {
                CameraMediaSendStatus(sends: cameraMediaSends)
            }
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
                        ConversationScreen(
                            conversationID: conversationID, makeModel: makeConversation,
                            onBack: { closeConversation(conversationID) },
                            onVisibility: onConversationVisibility
                        )
                    }
                case .requests:
                    if let model {
                        RequestsScreen(makeModel: model.makeRequestsModel, onBack: pop, onOpen: open)
                    }
                case .folders:
                    if let model {
                        FoldersScreen(model: model, onBack: pop)
                    }
                }
            }
        }
        #if DEBUG
        .overlay(alignment: .bottomLeading) {
            if UITestChatListTyping.isRequested() {
                UITestChatListTypingProbeView()
            }
        }
        #endif
        .storyComposerPresentation(Binding(get: { photoComposer }, set: { composer in
            if composer == nil {
                photoComposer?.closedFromOutside()
            }
            photoComposer = composer
        }))
        #if os(iOS)
        .fullScreenCover(item: $camera, onDismiss: finishCameraPresentation) { session in
            CameraSheet(session: session, actions: cameraQR, onOpenConversation: closeCameraForConversation) {
                camera = nil
            }
        }
        #else
        .sheet(item: $camera, onDismiss: finishCameraPresentation) { session in
            CameraSheet(session: session, actions: cameraQR, onOpenConversation: closeCameraForConversation) {
                camera = nil
            }
        }
        #endif
    }

    /// MSGR-31.2-IOS: the header's Camera button opens the full-screen camera (a fresh model per open; the capture
    /// session itself is the process's one `LiveCameraCapture`). MSGR-31.12-IOS: its QR chips are named by the
    /// shell's classifier.
    private func openCamera(photoLibraryOnly: Bool = false) {
        guard camera == nil, photoComposer == nil else { return }
        let seams = CameraWiring.sendSeams(mediaSendUpdate: cameraMediaSends.observer())
        var session = CameraWiring.makeSession(qrClassifier: cameraQR?.classifier, destination: .chatList, seams: seams)
        session.photoLibraryOnly = photoLibraryOnly
        if stories != nil {
            session.pickerOverride = {
                openPhotosAfterCamera = true
                camera = nil
            }
        }
        camera = session
    }

    private func openPhotos() {
        guard camera == nil, photoComposer == nil else { return }
        if let stories {
            photoComposer = stories.makeComposer(on: .photo) { photoComposer = nil }
        } else {
            #if os(iOS)
                openCamera(photoLibraryOnly: true)
            #else
                openCamera()
            #endif
        }
    }

    private func finishCameraPresentation() {
        if openPhotosAfterCamera {
            openPhotosAfterCamera = false
            openPhotos()
        } else {
            openConversationAfterCamera()
        }
    }

    /// MSGR-31.12-IOS: a scanned contact's Message closes the camera, then opens the conversation.
    private func closeCameraForConversation(_ conversationID: String) {
        conversationAfterCamera = conversationID
        camera = nil
    }

    /// Pushes the conversation a scanned contact asked for, once the cover has finished dismissing (a push while it
    /// is still leaving draws an empty destination).
    private func openConversationAfterCamera() {
        guard let conversationID = conversationAfterCamera else { return }
        conversationAfterCamera = nil
        open(conversationID)
    }

    /// The regular detail reads the trailing conversation from the same path used by the compact stack.
    private var contentPath: Binding<[ChatsRoute]> {
        guard showsConversationInDetail else { return $path }
        return Binding {
            ChatsRoute.contentPath(path)
        } set: { routes in
            if routes != ChatsRoute.contentPath(path) {
                path = routes
            }
        }
    }

    private func open(_ conversationID: String) {
        guard makeConversation != nil else { return }
        if showsConversationInDetail {
            path = ChatsRoute.contentPath(path)
        }
        path.append(.conversation(conversationID))
    }

    private func openRequests() {
        guard model != nil else { return }
        path.append(.requests)
    }

    private func openFolders() {
        guard model != nil else { return }
        path.append(.folders)
    }

    private func closeConversation(_ id: String) {
        guard path.last == .conversation(id) else { return }
        pop()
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
    /// The Chat folders screen (MSGR-4.18-IOS), from the chip row's Edit folders button.
    case folders

    static func contentPath(_ path: [Self]) -> [Self] {
        if case .conversation = path.last {
            return Array(path.dropLast())
        }
        return path
    }
}

/// The pushed Chat folders screen (MSGR-4.18-IOS): it works on the chat list's own model, so its renames, creates and
/// reorders reach the chip row through the one observation; the system bars are hidden. Also pushed by the split view.
struct FoldersScreen: View {
    let model: ChatListModel
    let onBack: @MainActor () -> Void

    var body: some View {
        ChatFoldersView(model: model, onBack: onBack)
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
    }
}

/// The pushed Message requests list (MSGR-5.7-IOS, also the split view's): built once per push, system bars hidden.
struct RequestsScreen: View {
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
///
/// MSGR-32.1-IOS: a size-class flip rebuilds this screen in the other layout without a back-out, so its composer is
/// mirrored into the shared `ShellState` while it is open and a new screen of the same conversation starts from it
/// (`ConversationModel.restoreSessionDraft`) — the same draft, byte for byte. MSGR-32.12-IOS's column builds it too.
struct ConversationScreen: View {
    @State private var model: ConversationModel
    @State private var sharedImageTake: Task<Void, Never>?
    @Environment(ShellState.self) private var shell: ShellState?
    /// MSGR-31.10-IOS: the composer's camera (Send posts to this conversation only, then lands back here).
    @State private var camera: CameraSession?
    @State private var cameraMediaSends = CameraMediaSends()
    private let onBack: @MainActor () -> Void
    private let conversationID: String
    private let onVisibility: @MainActor (String, Bool) -> Void

    init(
        conversationID: String, makeModel: ConversationFactory, onBack: @escaping @MainActor () -> Void,
        onVisibility: @escaping @MainActor (String, Bool) -> Void
    ) {
        _model = State(initialValue: makeModel(conversationID))
        self.onBack = onBack
        self.conversationID = conversationID
        self.onVisibility = onVisibility
    }

    var body: some View {
        ConversationView(model: model, onBack: onBack, onCamera: openCamera)
            .overlay(alignment: .bottom) { CameraMediaSendStatus(sends: cameraMediaSends) }.conversationFrameProbe()
            .modifier(CameraEntryCover(session: $camera))
            .onAppear {
                if let draft = shell?.draft(for: conversationID) {
                    model.restoreSessionDraft(draft)
                }
                onVisibility(conversationID, true)
                // MSGR-28.4-IOS: an image shared into this conversation from another app opens as its pending
                // attachment (the preview sheet; Send goes through the existing encrypted attachment path), decrypted
                // only now, off the main actor (MSGR-11.207-IOS). Leaving cancels the take, which keeps the share.
                sharedImageTake = Task {
                    if let shared = await ShareInbox.shared.takeImage(for: conversationID) {
                        model.pickAttachment(shared)
                    }
                }
            }
            .onDisappear {
                sharedImageTake?.cancel()
                sharedImageTake = nil
                onVisibility(conversationID, false)
            }
            .onChange(of: model.conversationRemoved) { _, removed in
                if removed {
                    onBack()
                }
            }
            .onChange(of: model.draft) { _, draft in
                shell?.recordDraft(draft, conversationID: conversationID)
            }
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
        #endif
            .navigationBarBackButtonHidden(true)
    }

    private func openCamera() {
        guard camera == nil else { return }
        let seams = CameraWiring.sendSeams(mediaSendUpdate: cameraMediaSends.observer())
        camera = CameraEntry.conversation(conversationID, seams: seams)
    }
}

/// The Calls tab (MSGR-8.8-IOS): call history read from the encrypted store (`CallHistoryView` over the launch's
/// `CallHistoryModel`, `AppEnvironment.makeCallHistory`). The public `init()` has no model: it renders the title and
/// the empty state without opening any database.
public struct CallsView: View {
    private let model: CallHistoryModel?

    public init() {
        model = nil
    }

    init(model: CallHistoryModel?) {
        self.model = model
    }

    public var body: some View {
        CallHistoryView(model: model)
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
