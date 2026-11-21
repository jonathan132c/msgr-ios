import SwiftUI

/// A story reply's quote block inside its bubble (MSGR-23.6-IOS): one line — "Story · First tomatoes of the year…",
/// "Your story · …" or "Story no longer available" — drawn on the quoted-reply block's tokens (`ConversationStyle`),
/// so the two blocks can never drift apart. The text comes from `ConversationPresenter.storyQuote`; no aci reaches it.
struct StoryReplyQuoteView: View {
    let messageID: String
    let text: String
    let ink: Color
    let fill: Color

    var body: some View {
        Text(text)
            .font(ConversationStyle.quoteFont)
            .lineLimit(2)
            .foregroundStyle(ink)
            .padding(.vertical, ConversationStyle.quoteVerticalPadding)
            .padding(.horizontal, ConversationStyle.quoteHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                fill, in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius, style: .continuous)
            )
            .accessibilityIdentifier("message-story-quote-\(messageID)")
    }
}
