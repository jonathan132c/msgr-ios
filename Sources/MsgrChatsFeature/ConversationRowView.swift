import MsgrDesign
import MsgrStorage
import SwiftUI

/// One 68 pt conversation row (design/msgr/Main.dc.html): the 48 pt circular avatar (the peer's profile picture,
/// MSGR-2.15-IOS, else initials, or the document icon for Note to Self, on the conversation's tint), the name and
/// trailing time, then the one-line muted preview and the
/// unread badge; a verified contact (MSGR-2.7-IOS) gets the accent check after the name. VoiceOver reads it as one
/// element: `<name>[, verified], <time>[, <n> unread]`, with the preview as its value.
/// Its context menu files it under a folder or removes it from one.
struct ConversationRowView: View {
    let row: ChatRow
    let folders: [ChatFolder]
    let onOpen: () -> Void
    let onAssign: (String?) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // MSGR-2.15-IOS: the avatar tile is drawn OVER the row's button, in the slot the button leaves for it, so it is
        // its own accessibility element (the button folds its children into one label) and a UI test can tell the
        // picture from the placeholder. It takes no touches: a tap on it still opens the conversation.
        ZStack(alignment: .leading) {
            rowButton
            avatar
                .padding(.leading, ChatListStyle.screenPadding)
                .allowsHitTesting(false)
        }
    }

    private var rowButton: some View {
        Button(action: onOpen) {
            HStack(spacing: ChatListStyle.rowSpacing) {
                Color.clear
                    .frame(width: ChatListStyle.avatarSize, height: ChatListStyle.avatarSize)
                VStack(alignment: .leading, spacing: ChatListStyle.rowTextSpacing) {
                    HStack(alignment: .firstTextBaseline, spacing: ChatListStyle.chipSpacing) {
                        Text(row.name)
                            .font(ChatListStyle.nameFont)
                            .foregroundStyle(ChatListStyle.name)
                            .lineLimit(1)
                        if row.isVerified {
                            Image(systemName: "checkmark")
                                .resizable()
                                .scaledToFit()
                                .frame(width: ChatListStyle.verifiedIconSize, height: ChatListStyle.verifiedIconSize)
                                .foregroundStyle(ChatListStyle.verified)
                                .accessibilityIdentifier("chat-row-verified-\(row.id)")
                        }
                        Spacer(minLength: 0)
                        Text(row.timeLabel)
                            .font(ChatListStyle.captionFont)
                            .foregroundStyle(row.isUnread ? ChatListStyle.unreadTime : ChatListStyle.time)
                            .lineLimit(1)
                    }
                    HStack(spacing: ChatListStyle.chipSpacing) {
                        Text(row.preview)
                            .font(ChatListStyle.bodyFont)
                            .foregroundStyle(ChatListStyle.preview)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        if let badge = row.badgeText {
                            Text(badge)
                                .font(ChatListStyle.badgeFont)
                                .foregroundStyle(ChatListStyle.badgeText)
                                .padding(.horizontal, ChatListStyle.badgePadding)
                                .frame(minWidth: ChatListStyle.badgeSize, minHeight: ChatListStyle.badgeSize)
                                .background(ChatListStyle.badgeFill, in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, ChatListStyle.screenPadding)
            .frame(minHeight: ChatListStyle.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityValue(row.preview)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat-row-\(row.id)")
        .contextMenu {
            ForEach(folders.filter { $0.id != row.folderID }) { folder in
                Button("Move to \(folder.name)") { onAssign(folder.id) }
            }
            if row.folderID != nil {
                Button("Remove from folder") { onAssign(nil) }
            }
        }
    }

    /// The peer's picture when it has one that decodes (MSGR-2.15-IOS), else the initials / Note-to-Self tile on the
    /// conversation's tint: `chat-row-<id>-avatar-image` or `chat-row-<id>-avatar-initials`.
    private var avatar: some View {
        MsgrAvatarView(
            picture: row.hasAvatarPicture ? row.avatar : nil,
            size: ChatListStyle.avatarSize,
            cornerRadius: ChatListStyle.avatarCornerRadius,
            identifierPrefix: "chat-row-\(row.id)",
            pictureLabel: ChatRowPresenter.avatarLabel(for: row.name),
            placeholderLabel: ChatRowPresenter.placeholderLabel(for: row)
        ) {
            placeholder
        }
    }

    private var placeholder: some View {
        let tint = ChatListStyle.tint(for: row)
        return ZStack {
            RoundedRectangle(cornerRadius: ChatListStyle.avatarCornerRadius, style: .continuous)
                .fill(tint.background)
            if row.isNoteToSelf {
                Image(systemName: "doc.text")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.iconSize, height: ChatListStyle.iconSize)
            } else {
                Text(row.initials)
                    .font(ChatListStyle.bodySemiBoldFont)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(tint.foreground)
    }
}
