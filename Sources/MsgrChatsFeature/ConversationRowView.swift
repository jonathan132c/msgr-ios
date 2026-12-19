import MsgrDesign
import MsgrStorage
import SwiftUI

/// One 68 pt conversation row (design/msgr/Main.dc.html): the 48 pt circular avatar (the peer's profile picture,
/// MSGR-2.15-IOS, else initials, or the document icon for Note to Self, on the conversation's tint), the name and
/// trailing time, then the one-line muted preview and the
/// unread badge; a verified contact (MSGR-2.7-IOS) gets a seal on the avatar. VoiceOver reads it as one
/// element: `<name>, <time>[, <n> unread][, avatar description][, safety number verified][, Allows screenshots]`, with
/// the preview as its value (MSGR-11.277-IOS: the screenshot warning dot is not a stop of its own).
/// Its context menu files it under a folder or removes it from one.
///
/// MSGR-32.12-IOS: `selection` is nil for the compact list (the row exactly as above). The iPad chat list column passes
/// whether this row is the open conversation: the row then rests on `--surface` in a radius-18 shape (the artboard's
/// selected row) through the shared press fill, and reports `.isSelected` to VoiceOver and UI tests.
struct ConversationRowView: View {
    let row: ChatRow
    let folders: [ChatFolder]
    /// nil: the compact list. Otherwise whether this row is the selected conversation (MSGR-32.12-IOS).
    var selection: Bool?
    let onOpen: () -> Void
    let onAssign: (String?) -> Void
    var onDelete: (() -> Void)?
    var disband: (() -> Void)?
    var canDisband: () -> Bool = { false }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// MSGR-33.10-IOS: with the other side's screenshot requirement applying and this device allowing screenshots, the
    /// row is locked: its preview line reads "Locked: screenshots allowed" (no draft, typing or attachment glyph).
    @Environment(\.msgrBlockScreenshots) private var blockScreenshots

    private var isLocked: Bool {
        row.isLocked(blockScreenshots: blockScreenshots)
    }

    var body: some View {
        // MSGR-2.15-IOS: the avatar tile is drawn OVER the row's button, in the slot the button leaves for it. It is
        // hidden from VoiceOver — the row stays one stop — and its decoded state is read into the row's own label, so
        // a UI test (and a VoiceOver user) can tell the picture from the placeholder. It takes no touches: a tap on it
        // still opens the conversation.
        let tile = avatar
        ZStack(alignment: .leading) {
            rowButton(label: ChatRowPresenter.rowAccessibilityLabel(
                for: row, avatar: tile.state, blockScreenshots: blockScreenshots
            ))
            // MSGR-11.277-IOS: the tile's dot is no accessibility element (`screenshotDotAccessibilityHidden`; on iOS
            // this ancestor `.accessibilityHidden` alone left it exposed) and the row's label names the flag instead.
            tile
                .msgrVerifiedAvatar(row.isVerified, identifier: "chat-row-verified-\(row.id)")
                .accessibilityHidden(true)
                .padding(.leading, inset)
                .allowsHitTesting(false)
        }
    }

    /// The row's side padding: the compact list's, or the iPad column's 12 pt (the artboard's `padding: 0 12px`).
    private var inset: CGFloat {
        selection == nil ? ChatListStyle.screenPadding : ChatListColumnStyle.rowPadding
    }

    private func rowButton(label: String) -> some View {
        Button(action: onOpen) {
            selectionPaint(
                HStack(spacing: ChatListStyle.rowSpacing) {
                    Color.clear
                        .frame(width: ChatListStyle.avatarSize, height: ChatListStyle.avatarSize)
                    rowText
                }
                .padding(.horizontal, inset)
                .frame(minHeight: ChatListStyle.rowHeight)
                .contentShape(Rectangle())
            )
        }
        // The compact row paints its held fill at the label; the split row paints its own rest fill (`selectionPaint`).
        .buttonStyle(MsgrPressStyle(paintsLabel: selection == nil, traceID: "chat-row-\(row.id)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        // MSGR-22.4-IOS: while typing, the label's trailing phrase is the copy; the hidden preview is not read.
        .accessibilityValue(
            row.typingText == nil || isLocked
                ? ChatRowPresenter.previewLine(for: row, blockScreenshots: blockScreenshots) : ""
        )
        .accessibilityAddTraits(selection == true ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier("chat-row-\(row.id)")
        .msgrPressContextMenu(isEnabled: row.folderID != nil || !folders.isEmpty || onDelete != nil || disband != nil) {
            ForEach(folders) { folder in
                if folder.id != row.folderID {
                    Button("Move to \(folder.name)") { onAssign(folder.id) }
                        .accessibilityIdentifier("msgr-menu-move-\(folder.id)")
                }
            }
            if row.folderID != nil {
                Button("Remove from folder") { onAssign(nil) }
                    .accessibilityIdentifier("msgr-menu-remove-folder")
            }
            if let onDelete {
                Button("Delete for me", role: .destructive, action: onDelete)
                    .accessibilityIdentifier("msgr-menu-delete-chat")
            }
            if let disband, canDisband() {
                Button("Disband", role: .destructive, action: disband)
                    .accessibilityIdentifier("msgr-menu-disband-chat")
            }
        }
    }

    /// The split row's fill: `--surface` while selected, else only the held `raised` (MSGR-32.12-IOS). The compact row
    /// (`selection == nil`) is returned untouched.
    @ViewBuilder
    private func selectionPaint(_ content: some View) -> some View {
        if let selected = selection {
            content.msgrPressFill(
                selected ? ChatListColumnStyle.selectedRowFill : nil,
                in: ChatListColumnStyle.rowShape,
                traceID: "chat-row-\(row.id)"
            )
        } else {
            content
        }
    }

    /// The name and time over the preview and the unread badge.
    private var rowText: some View {
        VStack(alignment: .leading, spacing: ChatListStyle.rowTextSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: ChatListStyle.chipSpacing) {
                Text(row.name)
                    .font(ChatListStyle.nameFont)
                    .foregroundStyle(ChatListStyle.name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(row.timeLabel)
                    .font(ChatListStyle.captionFont)
                    .foregroundStyle(row.isUnread ? ChatListStyle.unreadTime : ChatListStyle.time)
                    .lineLimit(1)
            }
            HStack(spacing: ChatListStyle.chipSpacing) {
                previewLine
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

    /// The muted preview, or while someone types the typing line in its place (MSGR-22.4-IOS); the time, badge and
    /// pinned state never change. Each line swaps in fading up from 3 pt below over 180 ms ease-out, without motion
    /// under Reduce Motion.
    @ViewBuilder private var previewLine: some View {
        let reduced = ChatRowTypingMotion.isReduced(system: systemReduceMotion)
        ZStack(alignment: .leading) {
            if let typing = row.typingText, !isLocked {
                ChatRowTypingView(conversationID: row.id, text: typing)
                    .transition(Self.swap(reduced: reduced))
            } else {
                Text(ChatRowPresenter.previewLine(for: row, blockScreenshots: blockScreenshots))
                    .font(ChatListStyle.bodyFont)
                    .foregroundStyle(ChatListStyle.preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .transition(Self.swap(reduced: reduced))
            }
        }
        .animation(
            reduced ? nil : .easeOut(duration: ChatRowTypingAnimation.swapDuration),
            value: row.typingText != nil
        )
    }

    /// The design's `swap-in`: the arriving line fades in from `typingSwapOffset` below; the leaving one goes at once.
    private static func swap(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .identity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: ChatListStyle.typingSwapOffset)),
            removal: .identity
        )
    }

    /// The peer's picture (MSGR-2.15-IOS) or the group photo (MSGR-6.16-IOS) when it decodes, else the initials /
    /// Note-to-Self tile on the
    /// conversation's tint; hidden from VoiceOver (the row's label carries its state and the screenshot flag).
    private var avatar: MsgrAvatarView<some View> {
        MsgrAvatarView(
            picture: row.hasAvatarPicture ? row.avatar : nil,
            size: ChatListStyle.avatarSize,
            cornerRadius: ChatListStyle.avatarCornerRadius,
            identifierPrefix: "chat-row-\(row.id)",
            pictureLabel: ChatRowPresenter.avatarLabel(for: row),
            placeholderLabel: ChatRowPresenter.placeholderLabel(for: row),
            accessibilityHidden: true,
            screenshotsAllowed: row.peerScreenshotsAllowed,
            screenshotDotAccessibilityHidden: true // MSGR-11.277-IOS: the row's label names the flag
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
