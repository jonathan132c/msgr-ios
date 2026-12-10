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
/// model report the conversation viewed (read receipts). Tapping the header's avatar and name pushes the contact
/// profile (MSGR-18.2-IOS, which holds Verify safety number) onto the surrounding navigation stack — Group info in a
/// group; its timer button pushes Disappearing messages (MSGR-5.3-IOS).
///
/// MSGR-5.7-IOS: the pinned banner sits above the list (a tap scrolls to the pinned message and advances the counter),
/// each bubble has the long-press menu, More opens the emoji sheet, and the header's More menu offers Block in an
/// accepted chat. MSGR-29.2-IOS: a press held on the list's background (outside every bubble) and the More menu's
/// Change chat background open `ChatBackgroundFlow`; the stored photo is drawn behind the list.
public struct ConversationView: View {
    @Bindable private var model: ConversationModel
    private let onBack: @MainActor () -> Void
    private let onCamera: (@MainActor () -> Void)? // MSGR-31.10-IOS: the shell's camera; nil draws no Camera button
    /// The message More reactions is open for.
    @State private var reactionTarget: ReactionTarget?
    /// The pushed Timer screen's model (MSGR-5.3-IOS), built once per push.
    @State private var timer: TimerModel?
    /// The pushed Group info screen's model (MSGR-6.3-IOS), built once per push.
    @State private var groupInfo: GroupInfoModel?
    /// The pushed contact profile's model (MSGR-18.2-IOS), built once per push.
    @State private var contactProfile: ContactProfileModel?
    /// The message list's keyboard / composer scroll policy (MSGR-4.12-IOS); a reference, so samples never re-render.
    @State private var scrolling = ConversationScrollCoordinator()
    /// Counts the coordinator's re-pin requests; each one restarts the list's follow task.
    @State private var followRequest = 0

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// Passed on to the view-once viewer's SecureContainer (MSGR-4.8-IOS's Block screenshots).
    @Environment(\.msgrBlockScreenshots) private var blockScreenshots
    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: ConversationModel, onBack: @escaping @MainActor () -> Void, onCamera: (@MainActor () -> Void)?) {
        self.model = model
        self.onBack = onBack
        self.onCamera = onCamera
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
                onVideoCall: model.videoCallAction,
                onChangeBackground: model.chatBackgroundAction
            )
            // Inserted only while it has a line to show, so an idle screen keeps the pre-ticket list layout.
            if model.isChatBackgroundLoading || model.chatBackgroundFailed {
                ChatBackgroundStatus(model: model)
            }
            pinnedAndMessages
            ComposerView(model: model, onCamera: onCamera)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ConversationStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .modifier(ChatBackgroundFlow(model: model))
        .onAppear {
            model.reduceMotionChanged(system: systemReduceMotion)
            model.start()
            model.isAppActive = scenePhase == .active
            model.isVisible = true
        }
        .onDisappear {
            // MSGR-18.2-IOS: the pushed contact profile reads this model's observed snapshot, and its own
            // `onAppear` can run before this one, so pushing it must not stop the observation; the profile's
            // `onDisappear` stops it once neither screen is up.
            if contactProfile == nil {
                model.screenDisappeared()
            } else {
                model.isVisible = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.isAppActive = phase == .active
        }
        .onChange(of: systemReduceMotion) { _, reduced in
            model.reduceMotionChanged(system: reduced)
        }
        .sheet(item: $reactionTarget) { target in
            ReactionPickerSheet { emoji in
                model.react(messageID: target.id, emoji: emoji)
                reactionTarget = nil
            }
        }
        .sheet(isPresented: previewingAttachment) {
            if let draft = model.attachmentPreviewDraft {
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
        .contactProfileDestination($contactProfile)
        .navigationDestination(isPresented: isShowingGroupInfo) {
            if let groupInfo {
                GroupInfoScreenView(model: groupInfo, onBack: { self.groupInfo = nil }, onDisband: onBack)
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

    /// Swiping away cancels a pick or dismisses an in-flight send's preview.
    private var previewingAttachment: Binding<Bool> {
        Binding(
            get: { model.attachmentPreviewDraft != nil },
            set: { presented in
                if !presented, model.attachmentPreviewDraft != nil {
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

    private var isShowingGroupInfo: Binding<Bool> {
        Binding(get: { groupInfo != nil }, set: {
            if !$0 {
                groupInfo = nil
            }
        })
    }

    /// The name block's destination: Group info for a group (MSGR-6.3-IOS), the contact profile otherwise
    /// (MSGR-18.2-IOS; Verify safety number now opens from its row).
    private func openHeaderDestination() {
        if model.isGroup {
            groupInfo = model.makeGroupInfoModel()
        } else {
            contactProfile = model.makeContactProfileModel()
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

    /// MSGR-4.12-IOS: a new last message still scrolls to the bottom (MSGR-4.11-IOS's follow) — except one RECEIVED
    /// while reading history, which is added without motion and shows the new-messages pill (MSGR-21.5-IOS,
    /// `conversationNewMessagesFollow`); a viewport resize (keyboard, interactive dismissal, draft growth, reply bar)
    /// goes through `ConversationScrollCoordinator`, which re-pins only a list that was at its newest message and never
    /// while the user drags. `conversationBottomFollow` performs both.
    private var messageList: some View {
        ScrollViewReader { proxy in
            messageScrollView
                .onAppear {
                    scrolling.onFollow = { followRequest += 1 }
                    // MSGR-21.2-IOS: a row enters only if the list was at its newest message when it arrived.
                    let coordinator = scrolling
                    model.observeListPosition { coordinator.isAtBottom }
                }
                .conversationNewMessagesFollow(
                    rows: model.rows,
                    request: followRequest,
                    coordinator: scrolling,
                    proxy: proxy
                )
        }
        .chatBackgroundPhoto(model.chatBackground)
    }
}

/// The message list's content: the bubbles, then the one-line notices under them (`ConversationListNotices`). Kept
/// apart from the view's body so `ConversationView` stays within the type length limit.
///
/// MSGR-4.14-IOS: the stack has no spacing of its own; each element carries the gap above it — `bubbleGap` (3 pt)
/// between two bubbles, `messageSpacing` (10 pt) around system rows, the notices and the sentinel, whose gap sits
/// outside its observed 1 pt frame, so the geometry MSGR-4.12/4.13-IOS read is unchanged. The bubbles' gaps are
/// published by the model once per snapshot (`ConversationModel.rowTopGaps`, MSGR-11.47-IOS), never rebuilt here.
private extension ConversationView {
    var messageScrollView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.rows) { row in
                    MessageBubbleView(
                        row: row,
                        model: model,
                        onQuote: { model.quote(messageID: row.id) },
                        onResetSession: { model.resetSecureSession() },
                        menu: menu(for: row)
                    )
                    .id(row.id)
                    .padding(.top, model.rowTopGaps[row.id] ?? 0)
                    // MSGR-21.2-IOS: a new row's send / receive entrance; a row at rest has no timeline.
                    .modifier(MessageEntranceModifier(
                        entrance: model.rowEntrances[row.id],
                        rowID: row.id,
                        coordinator: scrolling
                    ))
                }
                ConversationListNotices(model: model) { scrolling.trailingRowMeasured(overhang: $0) }
                Color.clear
                    .frame(height: 1)
                    .id(ConversationScrollCoordinator.bottomID)
                    .accessibilityHidden(true)
                    .conversationSentinelObservation(scrolling)
                    .padding(.top, ConversationListSlot.sentinel.gap(in: model))
            }
            .padding(.top, ConversationStyle.listTopPadding)
            .padding(.horizontal, ConversationStyle.listHorizontalPadding)
            .padding(.bottom, ConversationStyle.listBottomPadding)
            .conversationScrollSignals(scrolling, onBackgroundPress: model.presentChatBackgroundFlow)
        }
        .conversationSentinelViewport(scrolling)
        .conversationShortContentAlignment()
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
        // MSGR-11.202-IOS: the inserted background failure line (`ChatBackgroundStatus`) is announced here.
        .onChange(of: model.chatBackgroundFailed) { previous, current in
            if let announcement = ConversationPresenter.chatBackgroundFailedAnnouncement(
                previous: previous,
                current: current
            ) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        // MSGR-4.17-IOS: the typing row announces itself once, when it appears.
        .onChange(of: model.typingText) { previous, current in
            if let announcement = ConversationPresenter.typingAnnouncement(previous: previous, current: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
            // MSGR-4.30-IOS: its growth is no resize, so at the newest message the list re-pins to show it whole; its
            // removal closes that follow, since a removed row is never measured again.
            if current != nil {
                scrolling.trailingRowChanged()
            } else {
                scrolling.trailingRowEnded()
            }
        }
    }
}

/// The message More reactions is open for.
private struct ReactionTarget: Identifiable {
    let id: String
}
