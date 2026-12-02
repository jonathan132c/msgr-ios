import MsgrDesign
import SwiftUI

/// What a bubble's context menu can do (MSGR-5.7-IOS), bound to one row by `ConversationView`.
struct MessageMenuActions {
    /// Whether Edit is offered (this user's own text under 24 h old).
    let canEdit: Bool
    let react: (String) -> Void
    let more: () -> Void
    let reply: () -> Void
    let edit: () -> Void
    let togglePin: () -> Void
    let copy: () -> Void
    let deleteForMe: () -> Void
}

/// A bubble's long-press menu (MSGR-5.7-IOS): the six-emoji quick row (a palette), More, Reply, Edit (own messages
/// under 24 h), Pin / Unpin, Copy and Delete for me.
struct MessageContextMenu: View {
    let row: ConversationRow
    let actions: MessageMenuActions

    /// The quick row laid out as palettes of `ConversationStyle.quickReactionsPerPalette` (MSGR-5.24-IOS): the system
    /// palette splits the menu's width evenly between its cells, so six enlarged emoji in one row got 38.67 pt each;
    /// two rows of three keep every cell wider than the 44 pt touch target, in the presenter's order.
    static let quickReactionRows: [[String]] = stride(
        from: 0,
        to: ConversationPresenter.quickReactions.count,
        by: ConversationStyle.quickReactionsPerPalette
    ).map { start in
        let end = min(start + ConversationStyle.quickReactionsPerPalette, ConversationPresenter.quickReactions.count)
        return Array(ConversationPresenter.quickReactions[start ..< end])
    }

    var body: some View {
        ForEach(Self.quickReactionRows, id: \.self) { emojiRow in
            ControlGroup {
                ForEach(emojiRow, id: \.self) { emoji in
                    Button { actions.react(emoji) } label: {
                        Label { Text("React \(emoji)") } icon: { QuickReactionLabel(emoji: emoji) }
                    }
                    .accessibilityLabel("React \(emoji)")
                    .accessibilityIdentifier("message-react-\(emoji)")
                }
            }
            .controlGroupStyle(.palette)
            .menuActionDismissBehavior(.enabled)
        }
        Button(action: actions.more) { Label("More reactions", systemImage: "face.smiling") }
            .accessibilityIdentifier("message-menu-more")
        Button(action: actions.reply) { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            .accessibilityIdentifier("message-menu-reply")
        if actions.canEdit {
            Button(action: actions.edit) { Label("Edit", systemImage: "pencil") }
                .accessibilityIdentifier("message-menu-edit")
        }
        Button(action: actions.togglePin) {
            Label(row.isPinned ? "Unpin" : "Pin", systemImage: row.isPinned ? "pin.slash" : "pin")
        }
        .accessibilityIdentifier("message-menu-pin")
        Button(action: actions.copy) { Label("Copy", systemImage: "doc.on.doc") }
            .accessibilityIdentifier("message-menu-copy")
        Button(role: .destructive, action: actions.deleteForMe) { Label("Delete for me", systemImage: "trash") }
            .accessibilityIdentifier("message-menu-delete")
    }
}

/// The reaction pills under a bubble (MSGR-5.7-IOS): `surface2` with a `border` hairline, the emoji and its count;
/// this user's own reaction is outlined in `accent`.
struct ReactionPillRow: View {
    let rowID: String
    let pills: [ReactionPill]

    var body: some View {
        HStack(spacing: ConversationStyle.reactionSpacing) {
            ForEach(pills, id: \.self) { pill in
                Text(pill.text)
                    .font(ConversationStyle.reactionFont)
                    .foregroundStyle(ConversationStyle.reactionText)
                    .padding(.horizontal, ConversationStyle.reactionHorizontalPadding)
                    .padding(.vertical, ConversationStyle.reactionVerticalPadding)
                    .background(
                        ConversationStyle.reactionFill,
                        in: RoundedRectangle(cornerRadius: ConversationStyle.reactionCornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ConversationStyle.reactionCornerRadius, style: .continuous)
                            .strokeBorder(
                                pill.isMine ? ConversationStyle.reactionMineBorder : ConversationStyle.reactionBorder,
                                lineWidth: ConversationStyle.reactionBorderWidth
                            )
                    )
                    .accessibilityLabel(pill.accessibilityLabel)
                    .accessibilityIdentifier("message-reaction-\(rowID)-\(pill.emoji)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message-reactions-\(rowID)")
    }
}

/// More reactions (MSGR-5.7-IOS): the longer emoji list in a sheet, each at least 44 pt.
struct ReactionPickerSheet: View {
    let onPick: (String) -> Void

    private let columns = [GridItem(.adaptive(minimum: ConversationStyle.reactionPickerCell))]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns) {
                ForEach(ConversationPresenter.moreReactions, id: \.self) { emoji in
                    Button { onPick(emoji) } label: {
                        Text(emoji)
                            .font(ConversationStyle.bodyFont)
                            .frame(
                                minWidth: ConversationStyle.reactionPickerCell,
                                minHeight: ConversationStyle.reactionPickerCell
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MsgrPressStyle())
                    .accessibilityLabel("React \(emoji)")
                    .accessibilityIdentifier("reaction-picker-\(emoji)")
                }
            }
            .padding(ConversationStyle.requestPadding)
        }
        .background(ConversationStyle.screenBackground)
        .presentationDetents([.medium])
        .accessibilityIdentifier("reaction-picker")
    }
}
