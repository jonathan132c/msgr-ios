import MsgrDesign
import MsgrStorage
import SwiftUI

/// One 68 pt conversation row (design/msgr/Main.dc.html): the 48 pt circular avatar (initials, or the document icon
/// for Note to Self, on the conversation's tint), the name and trailing time, then the one-line muted preview and the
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
        Button(action: onOpen) {
            HStack(spacing: ChatListStyle.rowSpacing) {
                avatar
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

    private var avatar: some View {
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
        .frame(width: ChatListStyle.avatarSize, height: ChatListStyle.avatarSize)
        .accessibilityHidden(true)
    }
}
