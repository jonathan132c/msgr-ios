import MsgrDesign
import SwiftUI

/// The composer row (design/msgr/Conversation.dc.html): Add attachment, the Message field, then the 44 pt accent
/// button — Record voice message while the draft is empty, Send once there is text. Above it, the reply being written
/// (`quote`) with a 44 pt clear button.
///
/// MSGR-5.5-IOS (iOS): Add attachment is a menu of Photo Library (`PhotosPicker`), Camera and File (`.fileImporter`);
/// a pick opens `AttachmentPreviewSheet` (with View once for images). Record voice message is hold-to-record,
/// slide-up-to-lock (`VoiceRecorderButton`); while recording, the field shows the recording strip. On macOS (`swift
/// build`) both stay inert.
///
/// The field sets `textContentType(.none)`, so no AutoFill or other system text service is offered message text.
///
/// While a changed safety number blocks sending (`model.isSendBlocked`, MSGR-2.7-IOS), a banner with the change
/// ("Your safety number with X has changed") and an "Accept new safety number" button replaces the composer row; the
/// draft is kept for after Accept. An accept that could not be saved (`model.acceptFailed`, MSGR-11.21-IOS) adds
/// "Could not save. Try again." under the button, announced to VoiceOver, and the banner stays.
///
/// MSGR-5.7-IOS: a pending message request shows the Accept / Block / Report panel instead, a blocked peer "You
/// blocked this person · Unblock"; while an own message is being edited, an "Editing message" bar with a cancel button
/// sits above the field.
struct ComposerView: View {
    @Bindable var model: ConversationModel

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
                    .background(
                        ConversationStyle.sendFill,
                        in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
            if model.editingMessageID != nil {
                editingBar
            } else if let quote = model.quote {
                quoteBar(quote)
            }
            HStack(spacing: ConversationStyle.composerGap) {
                #if os(iOS)
                    AttachmentMenu(model: model) {
                        tileLabel(systemName: "plus")
                    }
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
    }

    private var field: some View {
        TextField(
            "Message",
            text: $model.draft,
            prompt: Text("Message").foregroundStyle(ConversationStyle.placeholder),
            axis: .vertical
        )
        .lineLimit(1 ... 5)
        .font(ConversationStyle.bodyFont)
        .foregroundStyle(ConversationStyle.fieldText)
        .tint(ConversationStyle.sendFill)
        #if os(iOS)
            .textContentType(.none)
        #endif
            .accessibilityLabel("Message")
            .accessibilityIdentifier("conversation-composer")
            .padding(.horizontal, ConversationStyle.composerFieldPadding)
            .frame(minHeight: ConversationStyle.minHitTarget)
            .background(
                ConversationStyle.fieldFill,
                in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
            )
    }

    /// "Editing message" with a 44 pt cancel button (MSGR-5.7-IOS).
    private var editingBar: some View {
        HStack(spacing: ConversationStyle.composerGap) {
            Text("Editing message")
                .font(ConversationStyle.quoteAuthorFont)
                .foregroundStyle(ConversationStyle.fieldText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("conversation-editing")
            Button(action: model.cancelEdit) {
                Image(systemName: "xmark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                    .foregroundStyle(ConversationStyle.placeholder)
                    .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel edit")
            .accessibilityIdentifier("conversation-editing-cancel")
        }
        .padding(.leading, ConversationStyle.quoteHorizontalPadding)
        .background(
            ConversationStyle.quoteOnSurfaceFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous)
        )
    }

    /// Replaces the field while a voice message records, and reads "Sending…" (no live dot) while it is sent.
    private var recordingStrip: some View {
        HStack(spacing: ConversationStyle.composerGap) {
            if ConversationPresenter.recordingStripShowsLiveDot(for: model.recording) {
                Circle()
                    .fill(ConversationStyle.recordingIndicator)
                    .frame(width: ConversationStyle.systemIconSize / 2, height: ConversationStyle.systemIconSize / 2)
                    .accessibilityHidden(true)
            }
            Text(ConversationPresenter.recordingStripText(for: model.recording))
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.placeholder)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ConversationStyle.composerFieldPadding)
        .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget)
        .background(
            ConversationStyle.fieldFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation-recording")
    }

    private func quoteBar(_ quote: ConversationModel.QuoteDraft) -> some View {
        HStack(spacing: ConversationStyle.composerGap) {
            VStack(alignment: .leading, spacing: ConversationStyle.quoteSpacing) {
                Text(quote.author)
                    .font(ConversationStyle.quoteAuthorFont)
                Text(quote.text)
                    .font(ConversationStyle.quoteFont)
                    .lineLimit(1)
            }
            .foregroundStyle(ConversationStyle.fieldText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("conversation-quote-draft")
            Button(action: model.clearQuote) {
                Image(systemName: "xmark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                    .foregroundStyle(ConversationStyle.placeholder)
                    .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
            .accessibilityIdentifier("conversation-quote-clear")
        }
        .padding(.leading, ConversationStyle.quoteHorizontalPadding)
        .background(
            ConversationStyle.quoteOnSurfaceFill,
            in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous)
        )
    }

    private func tileButton(
        systemName: String,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            tileLabel(systemName: systemName)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func tileLabel(systemName: String) -> some View {
        glyph(systemName)
            .foregroundStyle(ConversationStyle.attachmentForeground)
            .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
            .background(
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
                .background(
                    ConversationStyle.sendFill,
                    in: RoundedRectangle(cornerRadius: ConversationStyle.composerCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
