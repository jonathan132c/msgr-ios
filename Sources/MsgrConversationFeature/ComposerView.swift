import MsgrDesign
import SwiftUI

/// The composer row (design/msgr/Conversation.dc.html): Add attachment, the Message field, then the 44 pt accent
/// button — Record voice message while the draft is empty, Send once there is text. Above it, the reply being written
/// (`quote`) with a 44 pt clear button.
///
/// MSGR-5.5-IOS (iOS): Add attachment is a menu of Photo Library (`PhotosPicker`), Camera and File (`.fileImporter`);
/// a pick opens `AttachmentPreviewSheet` (with View once for images). Record voice message is hold-to-record,
/// slide-up-to-lock (`VoiceRecorderButton`); while recording, the field shows the recording strip. On macOS (`swift
/// build`) both stay inert. MSGR-31.10-IOS: beside Add attachment, the 44 pt Camera tile (`conversation-camera`) opens
/// the app's own camera through `onCamera` (the shell's), whose Send posts to this conversation only.
///
/// The field sets `textContentType(.none)`, so no AutoFill or other system text service is offered message text.
/// It writes through `model.composerText` (MSGR-4.31-IOS), never `draft` directly.
///
/// While a changed safety number blocks sending (`model.isSendBlocked`, MSGR-2.7-IOS), a banner with the change
/// ("Your safety number with X has changed") and an "Accept new safety number" button replaces the composer row; the
/// draft is kept for after Accept. An accept that could not be saved (`model.acceptFailed`, MSGR-11.21-IOS) adds
/// "Could not save. Try again." under the button, announced to VoiceOver, and the banner stays.
///
/// MSGR-5.7-IOS: a pending message request shows the Accept / Block / Report panel instead, a blocked peer "You
/// blocked this person · Unblock"; while an own message is being edited, an "Editing message" bar with a cancel button
/// sits above the field. The bars live in `ComposerView+Bars`.
///
/// MSGR-32.3-IOS: in the regular layout's conversation column with a hardware keyboard attached, Return sends,
/// Shift-Return inserts a newline, and the field ends in the "Return to send" hint (`ComposerHardwareKeyboard`).
struct ComposerView: View {
    @Bindable var model: ConversationModel
    /// MSGR-31.10-IOS: the Camera button's action — the shell's camera, sending to this conversation only. Nil draws no
    /// button.
    let onCamera: (@MainActor () -> Void)?

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// MSGR-32.3-IOS: Return sends and the "Return to send" hint shows only in the conversation column while a
    /// hardware keyboard is attached; the compact screen never gets either.
    @Environment(\.conversationChrome) private var chrome
    @Environment(\.msgrHardwareKeyboardAttached) private var hardwareKeyboardAttached

    private var hardwareReturnToSend: Bool {
        chrome.layout == .column && hardwareKeyboardAttached
    }

    var body: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            switch model.composerMode {
            case .messageRequest:
                RequestPanelView(
                    name: model.header.name,
                    onAccept: model.acceptRequest,
                    onBlock: model.block,
                    onReport: model.report
                )
            case .blocked:
                BlockedLineView(onUnblock: model.unblock)
            case .safetyNumberChanged:
                sendBlockedBanner
            case .compose:
                composerRow
            }
        }
        .padding(.top, ConversationStyle.composerTopPadding)
        .padding(.horizontal, ConversationStyle.composerHorizontalPadding)
        .padding(.bottom, ConversationStyle.composerBottomPadding)
        .msgrTestFrame(ConversationPresenter.composerIdentifier) // MSGR-33.16-IOS: the layout test's measured frame.
    }

    private var sendBlockedBanner: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            HStack(spacing: ConversationStyle.systemIconGap) {
                Image(systemName: "exclamationmark.shield")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                    .accessibilityHidden(true)
                Text(model.safetyNumberChangedText)
                    .font(ConversationStyle.captionFont)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(ConversationStyle.sendBlockedText)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("conversation-send-blocked")
            Button(action: model.acceptSafetyNumber) {
                Text(ConversationPresenter.acceptSafetyNumberTitle)
                    .font(ConversationStyle.systemActionFont)
                    .foregroundStyle(ConversationStyle.sendForeground)
                    .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget)
                    .msgrPressFill(
                        ConversationStyle.sendFill,
                        in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityIdentifier("conversation-accept-safety-number")
            if model.acceptFailed {
                Text(ConversationPresenter.acceptSafetyNumberFailedText)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(ConversationStyle.sendBlockedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("conversation-accept-failed")
            }
        }
        .onChange(of: model.acceptFailed) { previous, current in
            if let announcement = ConversationPresenter.acceptFailedAnnouncement(previous: previous, current: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        .padding(ConversationStyle.sendBlockedPadding)
        .frame(minHeight: ConversationStyle.sendBlockedMinHeight)
        .background(
            ConversationStyle.sendBlockedFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.sendBlockedCornerRadius, style: .continuous)
        )
    }

    private var composerRow: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            if !model.mentionCandidates.isEmpty {
                mentionBar
            }
            if model.editingMessageID != nil {
                editingBar
            } else if let quote = model.quote {
                quoteBar(quote)
            }
            if showsLinkPreviewBar {
                linkPreviewBar
            }
            if model.attachmentActivity.isPreparingVideo {
                photoProgress(ConversationPresenter.preparingVideoText, id: "attachment-video-preparing")
            } else if model.attachmentActivity.sendingVideos > 0 {
                photoProgress(ConversationPresenter.sendingVideoText, id: "attachment-video-sending")
            } else if model.attachmentActivity.isPreparingPhoto {
                photoProgress(ConversationPresenter.preparingPhotoText, id: "attachment-preparing")
            } else if model.attachmentActivity.sendingPhoto != nil, !model.attachmentActivity.showsSendingPhoto {
                photoProgress(ConversationPresenter.sendingPhotoText, id: "attachment-sending")
            }
            HStack(spacing: ConversationStyle.composerGap) {
                #if os(iOS)
                    AttachmentMenu(model: model) {
                        tileLabel(systemName: "plus")
                    }
                    .disabled(
                        model.attachmentActivity.isPreparingPhoto || model.attachmentActivity.sendingPhoto != nil
                            || model.attachmentActivity.isPreparingVideo
                    )
                    .accessibilityLabel("Add attachment")
                    .accessibilityIdentifier("conversation-add-attachment")
                #else
                    tileButton(
                        systemName: "plus",
                        label: "Add attachment",
                        identifier: "conversation-add-attachment"
                    ) {}
                        .disabled(true)
                #endif
                if let onCamera {
                    // MSGR-31.10-IOS: the app's camera, the same 44 pt tile as Add attachment.
                    tileButton(
                        systemName: "camera",
                        label: ConversationPresenter.cameraLabel,
                        identifier: "conversation-camera",
                        action: onCamera
                    )
                }
                if model.recording == .idle {
                    field
                } else {
                    recordingStrip
                }
                if model.canSend, model.recording == .idle {
                    sendButton(systemName: "arrow.up", label: "Send", identifier: "conversation-send") {
                        model.send()
                    }
                } else {
                    #if os(iOS)
                        VoiceRecorderButton(model: model)
                    #else
                        sendButton(
                            systemName: "mic",
                            label: "Record voice message",
                            identifier: "conversation-record-voice"
                        ) {}
                            .disabled(true)
                    #endif
                }
            }
        }
        // MSGR-4.12-IOS: the composing bar's frame (mentions, reply / edit bar and the field row), so UI tests can
        // prove the message list never runs under it. Only here: the request panel and the blocked line keep theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-composer-bar")
        // DEBUG probe (MSGR-32.5-IOS): the hosted tests measure that the inspector leaves the composer its room.
        .msgrTestFrame("conversation-composer-bar")
    }

    private func photoProgress(_ text: String, id: String) -> some View {
        HStack(spacing: ConversationStyle.composerGap) {
            PhotoProgress(label: text, tint: ConversationStyle.accentTint)
            Text(text)
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.headerForeground)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(id)
    }

    private var field: some View {
        TextField(
            "Message",
            // MSGR-4.31-IOS: through `composerText`, so a stale re-commit after Send never refills the field.
            text: $model.composerText,
            prompt: Text("Message").foregroundStyle(ConversationStyle.placeholder),
            axis: .vertical
        )
        .lineLimit(1 ... 5)
        .font(ConversationStyle.bodyFont)
        .foregroundStyle(ConversationStyle.fieldText)
        .tint(ConversationStyle.accentTint)
        #if os(iOS)
            .textContentType(.none)
        #endif
            .accessibilityLabel("Message")
            .accessibilityIdentifier("conversation-composer")
            .modifier(ComposerHardwareKeyboard(enabled: hardwareReturnToSend, canSend: model.canSend) { model.send() })
            .padding(.horizontal, ConversationStyle.composerFieldPadding)
            .frame(minHeight: ConversationStyle.minHitTarget)
            .background(
                ConversationStyle.fieldFill,
                in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
            )
            .msgrTestFrame("conversation-composer-field")
    }

    private func tileButton(
        systemName: String,
        label: String,
        identifier: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            tileLabel(systemName: systemName)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func tileLabel(systemName: String) -> some View {
        glyph(systemName)
            .foregroundStyle(ConversationStyle.attachmentForeground)
            .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
            .msgrPressFill(
                ConversationStyle.attachmentFill,
                in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
    }

    private func sendButton(
        systemName: String,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            glyph(systemName)
                .foregroundStyle(ConversationStyle.sendForeground)
                .frame(width: ConversationStyle.sendButtonSize, height: ConversationStyle.sendButtonSize)
                .msgrPressFill(
                    ConversationStyle.sendFill,
                    in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func glyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
    }
}

extension ComposerView {
    /// @mention autocomplete (MSGR-6.3-IOS): one 44 pt button per matching member name.
    private var mentionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ConversationStyle.composerGap) {
                ForEach(model.mentionCandidates, id: \.self) { name in
                    let outline = RoundedRectangle(
                        cornerRadius: ConversationStyle.quoteCornerRadius,
                        style: .continuous
                    )
                    Button { model.insertMention(name) } label: {
                        Text("@\(name)")
                            .font(ConversationStyle.quoteAuthorFont)
                            .foregroundStyle(ConversationStyle.fieldText)
                            .padding(.horizontal, ConversationStyle.quoteHorizontalPadding)
                            .frame(minHeight: ConversationStyle.minHitTarget)
                            .msgrPressFill(ConversationStyle.quoteOnSurfaceFill, in: outline)
                            .contentShape(.interaction, outline)
                    }
                    .buttonStyle(MsgrPressStyle(paintsLabel: false))
                    .accessibilityIdentifier("conversation-mention-\(name)")
                }
            }
        }
        .accessibilityIdentifier("conversation-mentions")
    }
}
