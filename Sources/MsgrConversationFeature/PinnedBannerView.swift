import MsgrDesign
import SwiftUI

/// The pinned banner at the top of the conversation (MSGR-5.7-IOS): "Pinned: <text>" and the "1 of 3" counter. A tap
/// scrolls to the pinned message and advances to the next pin. At least 44 pt tall.
struct PinnedBannerView: View {
    let content: PinnedBannerContent
    let onTap: () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: ConversationStyle.systemIconGap) {
                Image(systemName: "pin.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                    .foregroundStyle(ConversationStyle.pinnedIcon)
                    .accessibilityHidden(true)
                Text(content.text)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(ConversationStyle.pinnedText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("conversation-pinned-text")
                Text(content.counter)
                    .font(ConversationStyle.statusFont)
                    .foregroundStyle(ConversationStyle.pinnedCounter)
                    .accessibilityIdentifier("conversation-pinned-counter")
            }
            .padding(.horizontal, ConversationStyle.pinnedHorizontalPadding)
            .frame(minHeight: ConversationStyle.pinnedHeight)
            .msgrPressFill(
                ConversationStyle.pinnedFill,
                in: RoundedRectangle(cornerRadius: ConversationStyle.pinnedCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityElement(children: .contain)
        .accessibilityHint("Shows the pinned message")
        .accessibilityIdentifier("conversation-pinned-banner")
        .padding(.horizontal, ConversationStyle.listHorizontalPadding)
    }
}
