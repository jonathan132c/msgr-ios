import SwiftUI

/// The bars `ComposerView` stacks above or in place of its field: the "Editing message" bar (MSGR-5.7-IOS), the reply
/// being written and the voice-recording strip (MSGR-5.5-IOS). Kept apart so `ComposerView` stays within the type
/// length limit; every visual value still goes through `ConversationStyle`.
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
