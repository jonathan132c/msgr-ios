import SwiftUI

/// The bars `ComposerView` stacks above or in place of its field: the "Editing message" bar (MSGR-5.7-IOS), the reply
/// being written, the draft's link preview (MSGR-5.13-IOS) and the voice-recording strip (MSGR-5.5-IOS). Kept apart so
/// `ComposerView` stays within the type length limit; every visual value still goes through `ConversationStyle`.
extension ComposerView {
    /// "Editing message" with a 44 pt cancel button (MSGR-5.7-IOS).
    var editingBar: some View {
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
    var recordingStrip: some View {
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

    /// MSGR-5.13-IOS: whether the draft's link-preview bar has anything to show (a card, its progress or failure, or
    /// the Generate preview button).
    var showsLinkPreviewBar: Bool {
        switch model.linkPreview {
        case .loading, .loaded, .failed: true
        case .idle, .removed: model.linkPreviewOfferURL != nil
        }
    }

    /// MSGR-5.13-IOS: the draft's link preview above the field — the card (or "Loading preview…") with a 44 pt Remove
    /// button, the failure line, and the 44 pt Generate preview button while one is offered. Growing or shrinking it
    /// resizes the composer bar like the reply bar does, which `ConversationScrollState` re-pins.
    var linkPreviewBar: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            switch model.linkPreview {
            case .loading:
                HStack(spacing: ConversationStyle.composerGap) {
                    ProgressView()
                        .accessibilityHidden(true)
                    Text(ConversationPresenter.linkPreviewLoadingText)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.placeholder)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    removeLinkPreviewButton
                }
                .padding(.leading, ConversationStyle.quoteHorizontalPadding)
                .background(
                    ConversationStyle.linkPreviewComposerFill,
                    in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous)
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("conversation-link-preview-loading")
            case let .loaded(card):
                HStack(alignment: .top, spacing: ConversationStyle.composerGap) {
                    LinkPreviewCardView(
                        hostname: card.hostname,
                        title: card.title,
                        description: card.description,
                        thumbnail: card.image.flatMap(AttachmentImageView.image(from:)),
                        outgoing: false
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        ConversationPresenter.linkPreviewLabel(title: card.title, hostname: card.hostname)
                    )
                    .accessibilityIdentifier("conversation-link-preview-draft")
                    removeLinkPreviewButton
                }
            case .failed:
                Text(ConversationPresenter.linkPreviewFailedText)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(ConversationStyle.noticeText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("conversation-link-preview-failed")
            case .idle, .removed:
                EmptyView()
            }
            if let url = model.linkPreviewOfferURL {
                Button(action: model.generateLinkPreview) {
                    Text(ConversationPresenter.generateLinkPreviewTitle)
                        .font(ConversationStyle.systemActionFont)
                        .foregroundStyle(ConversationStyle.linkPreviewActionText)
                        .padding(.horizontal, ConversationStyle.quoteHorizontalPadding)
                        .frame(maxWidth: .infinity, minHeight: ConversationStyle.minHitTarget, alignment: .leading)
                        .background(
                            ConversationStyle.linkPreviewComposerFill,
                            in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ConversationPresenter.generateLinkPreviewLabel(for: url))
                .accessibilityIdentifier("conversation-generate-link-preview")
            }
        }
    }

    /// Remove link preview: 44 pt, cancels a running fetch.
    private var removeLinkPreviewButton: some View {
        Button(action: model.removeLinkPreview) {
            Image(systemName: "xmark")
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                .foregroundStyle(ConversationStyle.placeholder)
                .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ConversationPresenter.removeLinkPreviewTitle)
        .accessibilityIdentifier("conversation-link-preview-remove")
    }

    /// The reply being written, with a 44 pt clear button.
    func quoteBar(_ quote: ConversationModel.QuoteDraft) -> some View {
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
}
