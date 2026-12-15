import MsgrDesign
import SwiftUI

extension ConversationStyle {
    // MARK: Lock feedback banner (MSGR-33.16-IOS)

    static let lockFeedbackFill = MsgrColor.surface2
    static let lockFeedbackCornerRadius = MsgrMetric.safetyNumberBannerCornerRadius
    static let lockFeedbackPadding = MsgrMetric.safetyNumberBannerPadding
    static let lockFeedbackMargin = MsgrMetric.screenPadding
    static let lockFeedbackGap = MsgrMetric.messageSpacing
    static let lockFeedbackGlyph = MsgrColor.muted
    static let lockFeedbackIcon = MsgrMetric.iconSize
    static let lockFeedbackText = MsgrColor.text
}

/// The note above the composer while one of the peer's devices reports it cannot read this chat (MSGR-33.16-IOS):
/// "<Name> can't read this chat until they turn on Block screenshots." It is its own row in the conversation's stack,
/// between the message list and the composer — never an overlay — so it can neither cover nor disable the composer.
struct ConversationLockFeedbackBanner: View {
    let name: String

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ConversationStyle.lockFeedbackCornerRadius, style: .continuous)
    }

    var body: some View {
        HStack(spacing: ConversationStyle.lockFeedbackGap) {
            Image(systemName: "lock.fill")
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.lockFeedbackIcon, height: ConversationStyle.lockFeedbackIcon)
                .foregroundStyle(ConversationStyle.lockFeedbackGlyph)
                .accessibilityHidden(true)
            Text(ConversationPresenter.screenshotLockFeedback(name: name))
                .font(ConversationStyle.captionFont)
                .foregroundStyle(ConversationStyle.lockFeedbackText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(ConversationStyle.lockFeedbackPadding)
        .background(ConversationStyle.lockFeedbackFill, in: shape)
        .padding(.horizontal, ConversationStyle.lockFeedbackMargin)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(ConversationPresenter.screenshotLockFeedbackIdentifier)
        .msgrTestFrame(ConversationPresenter.screenshotLockFeedbackIdentifier)
    }
}
