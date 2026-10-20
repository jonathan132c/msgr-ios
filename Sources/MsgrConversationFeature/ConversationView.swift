import MsgrCore
import MsgrDesign
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// The conversation screen (MSGR-4.6-IOS), laid out as design/msgr/Conversation.dc.html top to bottom: the header, the
/// bottom-anchored message list (system rows, bubbles, the typing row) and the composer. Every color, face and size
/// comes from `ConversationStyle`.
///
/// It is registered as the sensitive `.conversation` screen (`msgrSensitiveScreen`) for MSGR-4.8-IOS's screenshot and
/// recording blocking — which is NOT in force until that ticket lands. While on screen with the app active it lets the
/// model report the conversation viewed (read receipts). Tapping the header's avatar and name pushes Verify safety
/// number (MSGR-2.7-IOS) onto the surrounding navigation stack; its timer button pushes Disappearing messages
/// (MSGR-5.3-IOS).
///
/// MSGR-5.7-IOS: the pinned banner sits above the list (a tap scrolls to the pinned message and advances the counter),
/// each bubble has the long-press menu, More opens the emoji sheet, and the header's More menu offers Block in an
/// accepted chat.
public struct ConversationView: View {
    @Bindable private var model: ConversationModel
    private let onBack: @MainActor () -> Void
    /// The pushed Verify screen's model, built once per push.
    @State private var safetyNumber: SafetyNumberModel?
    /// The message More reactions is open for.
    @State private var reactionTarget: ReactionTarget?
    /// The pushed Timer screen's model (MSGR-5.3-IOS), built once per push.
    @State private var timer: TimerModel?
    /// The pushed Group info screen's model (MSGR-6.3-IOS), built once per push.
    @State private var groupInfo: GroupInfoModel?
    /// The message list's keyboard / composer scroll policy (MSGR-4.12-IOS); a reference, so samples never re-render.
    @State private var scrolling = ConversationScrollCoordinator()
    /// Counts the coordinator's re-pin requests; each one restarts the list's follow task.
    @State private var followRequest = 0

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
                onBlock: blockAction,
                onTimer: timerAction,
                onVoiceCall: voiceCallAction,
                onVideoCall: model.videoCallAction
            )
            pinnedAndMessages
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
            model.screenDisappeared()
        }
        .onChange(of: scenePhase) { _, phase in
            model.isAppActive = phase == .active
        }
        .sheet(item: $reactionTarget) { target in
            ReactionPickerSheet { emoji in
                model.react(messageID: target.id, emoji: emoji)
                reactionTarget = nil
            }
        }
        .sheet(isPresented: previewingAttachment) {
            if let draft = model.attachmentDraft {
                AttachmentPreviewSheet(model: model, draft: draft)
                    .presentationDetents([.medium, .large])
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: viewingOnce) { viewOnceViewer }
        .fullScreenCover(isPresented: viewingImage) { imageViewer }
        #else
        .sheet(isPresented: viewingOnce) { viewOnceViewer }
        .sheet(isPresented: viewingImage) { imageViewer }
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

    /// MSGR-5.9-IOS: the image viewer is up while a photo is presented; however it is dismissed, its bytes are
    /// dropped. A cover leaves the message list in place, so closing it returns to the same position.
    private var viewingImage: Binding<Bool> {
        Binding(get: { model.imageViewer != nil }, set: {
            if !$0 {
                model.closeImageViewer()
            }
        })
    }

    @ViewBuilder
    private var imageViewer: some View {
        if model.imageViewer != nil {
            ImageViewer(
                content: model.imageViewerContent,
                blockScreenshots: blockScreenshots,
                onRetry: { model.retryImage() },
                onClose: { model.closeImageViewer() }
            )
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

    /// The header's Block, offered only in an accepted, unblocked 1:1 chat (a group, MSGR-6.3-IOS, has no peer to
    /// block).
    private var blockAction: (() -> Void)? {
        guard !model.isGroup,
              model.composerMode == .compose || model.composerMode == .safetyNumberChanged
        else { return nil }
        let model = model
        return { model.block() }
    }

    /// The header's Disappearing messages: nil (disabled) while the chat is a pending request or blocked, since a
    /// timer change is sent to the peer (MSGR-5.7-IOS; `MessageSender.sendTimerUpdate` refuses it too).
    private var timerAction: (() -> Void)? {
        guard model.composerMode != .messageRequest, model.composerMode != .blocked else { return nil }
        return { timer = model.makeTimerModel() }
    }

    /// The header's Voice call (MSGR-8.3-IOS): nil (disabled) unless the model offers it — a 1:1 chat that is accepted,
    /// unblocked and trusted. The shell presents the call screen once the call is placed.
    private var voiceCallAction: (() -> Void)? {
        guard model.canStartVoiceCall else { return nil }
        let model = model
        return { Task { await model.startVoiceCall() } }
    }

    /// The pinned banner over the message list; a tap scrolls to the pinned message and advances the counter.
    private var pinnedAndMessages: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if let banner = model.pinnedBanner {
                    PinnedBannerView(content: banner) {
                        if let target = model.tapPinnedBanner() {
                            withAnimation(.snappy) { proxy.scrollTo(target, anchor: .center) }
                        }
                    }
                    .disabled(!model.canTapPinnedBanner)
                }
                messageList
            }
        }
    }

    /// The long-press menu's actions for `row`; nil for a system row and while the chat is a request or blocked.
    private func menu(for row: ConversationRow) -> MessageMenuActions? {
        guard row.kind != .system, model.composerMode != .messageRequest, model.composerMode != .blocked else {
            return nil
        }
        return MessageMenuActions(
            canEdit: model.canEdit(row),
            react: { model.react(messageID: row.id, emoji: $0) },
            more: { reactionTarget = ReactionTarget(id: row.id) },
            reply: { model.quote(messageID: row.id) },
            edit: { model.beginEdit(messageID: row.id) },
            togglePin: { model.togglePin(messageID: row.id) },
            copy: { MessagePasteboard.copy(row.text) },
            deleteForMe: { model.deleteForMe(messageID: row.id) }
        )
    }

    /// MSGR-4.12-IOS: a new last message still scrolls to the bottom (MSGR-4.11-IOS's follow); a viewport resize
    /// (keyboard, interactive dismissal, draft growth, reply bar) goes through `ConversationScrollCoordinator`, which
    /// re-pins only a list that was at its newest message and never while the user drags. `conversationBottomFollow`
    /// performs both.
    private var messageList: some View {
        ScrollViewReader { proxy in
            messageScrollView
                .onAppear { scrolling.onFollow = { followRequest += 1 } }
                .conversationBottomFollow(
                    lastMessageID: model.rows.last?.id,
                    request: followRequest,
                    coordinator: scrolling,
                    proxy: proxy
                )
        }
    }
}

/// The message list's content: the bubbles, then the one-line notices under them. Kept apart from the view's body so
/// `ConversationView` stays within the type length limit.
private extension ConversationView {
    var messageScrollView: some View {
        ScrollView {
            LazyVStack(spacing: ConversationStyle.messageSpacing) {
                ForEach(model.rows) { row in
                    MessageBubbleView(
                        row: row,
                        model: model,
                        onQuote: { model.quote(messageID: row.id) },
                        onResetSession: { model.resetSecureSession() },
                        menu: menu(for: row)
                    )
                    .id(row.id)
                }
                if let notice = model.requestNotice {
                    Text(notice)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.systemText)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("conversation-request-notice")
                }
                if model.interactionFailed {
                    Text(ConversationPresenter.interactionFailedText)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.systemText)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("conversation-interaction-failed")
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
                    .id(ConversationScrollCoordinator.bottomID)
                    .accessibilityHidden(true)
                    .onGeometryChange(for: ConversationScrollState.Sample?.self) { sentinel in
                        ConversationScrollState.Sample(sentinel: sentinel)
                    } action: { sample in
                        scrolling.observe(sample)
                    }
            }
            .padding(.top, ConversationStyle.listTopPadding)
            .padding(.horizontal, ConversationStyle.listHorizontalPadding)
            .padding(.bottom, ConversationStyle.listBottomPadding)
            .conversationScrollSignals(scrolling)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        // MSGR-5.11-IOS: a tapped message link opens only through `MessageLinkOpening`, which re-checks it.
        .environment(\.openURL, MessageLinkOpening.action)
        .accessibilityIdentifier("conversation-messages")
        // MSGR-11.32-IOS: the one-line notices are inserted text, which VoiceOver does not read by itself.
        .onChange(of: model.requestNotice) { previous, current in
            if let announcement = ConversationPresenter.requestNoticeAnnouncement(
                previous: previous,
                current: current
            ) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        .onChange(of: model.interactionFailed) { previous, current in
            if let announcement = ConversationPresenter.interactionFailedAnnouncement(
                previous: previous,
                current: current
            ) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
    }
}

/// The message More reactions is open for.
private struct ReactionTarget: Identifiable {
    let id: String
}
