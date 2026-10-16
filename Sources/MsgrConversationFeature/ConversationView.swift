import MsgrCore
import MsgrDesign
import SwiftUI

/// The conversation screen (MSGR-4.6-IOS), laid out as design/msgr/Conversation.dc.html top to bottom: the header, the
/// bottom-anchored message list (system rows, bubbles, the typing row) and the composer. Every color, face and size
/// comes from `ConversationStyle`.
///
/// It is registered as the sensitive `.conversation` screen (`msgrSensitiveScreen`) for MSGR-4.8-IOS's screenshot and
/// recording blocking — which is NOT in force until that ticket lands. While on screen with the app active it lets the
/// model report the conversation viewed (read receipts). Tapping the header's avatar and name pushes Verify safety
/// number (MSGR-2.7-IOS) onto the surrounding navigation stack; its timer button pushes Disappearing messages
/// (MSGR-5.3-IOS).
public struct ConversationView: View {
    @Bindable private var model: ConversationModel
    private let onBack: @MainActor () -> Void
    /// The pushed Verify screen's model, built once per push.
    @State private var safetyNumber: SafetyNumberModel?
    /// The pushed Timer screen's model (MSGR-5.3-IOS), built once per push.
    @State private var timer: TimerModel?
    /// The pushed Group info screen's model (MSGR-6.3-IOS), built once per push.
    @State private var groupInfo: GroupInfoModel?

    @Environment(\.scenePhase) private var scenePhase
    /// Passed on to the view-once viewer's SecureContainer (MSGR-4.8-IOS's Block screenshots).
    @Environment(\.msgrBlockScreenshots) private var blockScreenshots
    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: ConversationModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(spacing: 0) {
            ConversationHeader(
                content: model.header,
                onBack: onBack,
                onVerify: openHeaderDestination,
                onTimer: { timer = model.makeTimerModel() }
            )
            messageList
            ComposerView(model: model)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ConversationStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .onAppear {
            model.start()
            model.isAppActive = scenePhase == .active
            model.isVisible = true
        }
        .onDisappear {
            model.isVisible = false
            model.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            model.isAppActive = phase == .active
        }
        .sheet(isPresented: previewingAttachment) {
            if let draft = model.attachmentDraft {
                AttachmentPreviewSheet(model: model, draft: draft)
                    .presentationDetents([.medium, .large])
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: viewingOnce) { viewOnceViewer }
        #else
        .sheet(isPresented: viewingOnce) { viewOnceViewer }
        #endif
        .navigationDestination(isPresented: isShowingSafetyNumber) {
            if let safetyNumber {
                SafetyNumberView(model: safetyNumber) { self.safetyNumber = nil }
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                #endif
                    .navigationBarBackButtonHidden(true)
            }
        }
        .navigationDestination(isPresented: isShowingGroupInfo) {
            if let groupInfo {
                GroupInfoScreenView(model: groupInfo) { self.groupInfo = nil }
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                #endif
                    .navigationBarBackButtonHidden(true)
            }
        }
        .navigationDestination(isPresented: isShowingTimer) {
            if let timer {
                TimerScreenView(model: timer) { self.timer = nil }
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                #endif
                    .navigationBarBackButtonHidden(true)
            }
        }
    }

    private var isShowingTimer: Binding<Bool> {
        Binding(
            get: { timer != nil },
            set: { shown in
                if !shown {
                    timer = nil
                }
            }
        )
    }

    /// The preview sheet is up while a picked file waits; swiping it away cancels the pick.
    private var previewingAttachment: Binding<Bool> {
        Binding(
            get: { model.attachmentDraft != nil },
            set: { presented in
                if !presented, model.attachmentDraft != nil {
                    model.cancelAttachment()
                }
            }
        )
    }

    /// The view-once viewer is up while a photo is shown; however it is dismissed, the photo is consumed.
    private var viewingOnce: Binding<Bool> {
        Binding(
            get: { model.viewOnce != nil },
            set: { presented in
                if !presented {
                    model.closeViewOnce()
                }
            }
        )
    }

    @ViewBuilder
    private var viewOnceViewer: some View {
        if let presentation = model.viewOnce {
            ViewOnceViewer(presentation: presentation, blockScreenshots: blockScreenshots) {
                model.closeViewOnce()
            }
        }
    }

    private var isShowingSafetyNumber: Binding<Bool> {
        Binding(
            get: { safetyNumber != nil },
            set: { shown in
                if !shown {
                    safetyNumber = nil
                }
            }
        )
    }

    private var isShowingGroupInfo: Binding<Bool> {
        Binding(get: { groupInfo != nil }, set: {
            if !$0 {
                groupInfo = nil
            }
        })
    }

    /// The name block's destination: Group info for a group (MSGR-6.3-IOS), Verify safety number otherwise.
    private func openHeaderDestination() {
        if model.isGroup {
            groupInfo = model.makeGroupInfoModel()
        } else {
            safetyNumber = model.makeSafetyNumberModel()
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                messageScrollView
                    .task(id: ScrollRevision(lastMessageID: model.rows.last?.id, height: viewport.size.height)) {
                        // The database observation arrives asynchronously. Scroll only after SwiftUI installs
                        // the new rows, and repeat when the keyboard changes the available viewport.
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo("conversation-bottom", anchor: .bottom)
                    }
            }
        }
    }

    private struct ScrollRevision: Equatable {
        let lastMessageID: String?
        let height: CGFloat
    }

    private var messageScrollView: some View {
        ScrollView {
            LazyVStack(spacing: ConversationStyle.messageSpacing) {
                ForEach(model.rows) { row in
                    MessageBubbleView(
                        row: row,
                        model: model,
                        onQuote: { model.quote(messageID: row.id) },
                        onResetSession: { model.resetSecureSession() }
                    )
                }
                if let typing = model.typingText {
                    Text(typing)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.typingText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("conversation-typing")
                }
                if let notice = model.attachmentNotice {
                    Text(notice)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.noticeText)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("conversation-attachment-notice")
                }
                if model.sendFailed {
                    Text("Message not sent.")
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.systemText)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("conversation-send-failed")
                }
                if model.phase == .failed {
                    Text("This conversation could not be loaded.")
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.systemText)
                        .accessibilityIdentifier("conversation-load-failed")
                }
                Color.clear
                    .frame(height: 1)
                    .id("conversation-bottom")
                    .accessibilityHidden(true)
            }
            .padding(.top, ConversationStyle.listTopPadding)
            .padding(.horizontal, ConversationStyle.listHorizontalPadding)
            .padding(.bottom, ConversationStyle.listBottomPadding)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("conversation-messages")
    }
}
