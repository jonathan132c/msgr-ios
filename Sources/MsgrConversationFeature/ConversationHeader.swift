import MsgrDesign
import SwiftUI

/// The 56 pt conversation header (design/msgr/Conversation.dc.html): Back to chats, the initials avatar, the name with
/// its Verified slot and the subtitle, then Video call and Voice call — present but disabled until MSGR-8.3-IOS.
struct ConversationHeader: View {
    let content: ConversationHeaderContent
    let onBack: () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: ConversationStyle.headerGap) {
            HeaderButton(
                systemName: "chevron.left",
                label: "Back to chats",
                identifier: "conversation-back",
                action: onBack
            )
            avatar
            VStack(alignment: .leading, spacing: ConversationStyle.titleLineGap) {
                HStack(spacing: ConversationStyle.titleGap) {
                    Text(content.name)
                        .font(ConversationStyle.nameFont)
                        .foregroundStyle(ConversationStyle.headerForeground)
                        .lineLimit(1)
                        .accessibilityIdentifier("conversation-title")
                    if content.isVerified {
                        Image(systemName: "checkmark")
                            .resizable()
                            .scaledToFit()
                            .frame(
                                width: ConversationStyle.verifiedIconSize,
                                height: ConversationStyle.verifiedIconSize
                            )
                            .foregroundStyle(ConversationStyle.verified)
                            .accessibilityLabel("Verified")
                            .accessibilityIdentifier("conversation-verified")
                    }
                }
                if !content.subtitle.isEmpty {
                    HStack(spacing: ConversationStyle.subtitleIconGap) {
                        Image(systemName: "timer")
                            .resizable()
                            .scaledToFit()
                            .frame(
                                width: ConversationStyle.subtitleIconSize,
                                height: ConversationStyle.subtitleIconSize
                            )
                            .accessibilityHidden(true)
                        Text(content.subtitle)
                            .font(ConversationStyle.captionFont)
                            .lineLimit(1)
                    }
                    .foregroundStyle(ConversationStyle.subtitle)
                    .accessibilityIdentifier("conversation-subtitle")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Calling lands with MSGR-8.3-IOS.
            HeaderButton(systemName: "video", label: "Video call", identifier: "conversation-video-call") {}
                .disabled(true)
            HeaderButton(systemName: "phone", label: "Voice call", identifier: "conversation-voice-call") {}
                .disabled(true)
        }
        .padding(.horizontal, ConversationStyle.headerInset)
        .frame(minHeight: ConversationStyle.headerHeight)
    }

    private var avatar: some View {
        let tint = ConversationStyle.tint(index: content.tintIndex)
        return Text(content.initials)
            .font(ConversationStyle.avatarFont)
            .lineLimit(1)
            .foregroundStyle(tint.foreground)
            .frame(width: ConversationStyle.avatarSize, height: ConversationStyle.avatarSize)
            .background(
                tint.background,
                in: RoundedRectangle(cornerRadius: ConversationStyle.avatarCornerRadius, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// A 44 pt borderless header button with a 22 pt glyph.
private struct HeaderButton: View {
    let systemName: String
    let label: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.iconSize, height: ConversationStyle.iconSize)
                .foregroundStyle(ConversationStyle.headerForeground)
                .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
