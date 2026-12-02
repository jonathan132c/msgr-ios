import MsgrDesign
import SwiftUI

/// The reply bar in the viewer's reserved bottom area (MSGR-23.6-IOS, design/msgr/StoryViewer.dc.html lines 55-60):
/// a 48 pt capsule field "Reply to <First name>…" and the three 44 pt React buttons, 12 pt from the sides and 30 pt
/// from the bottom. Focusing the field holds the story; the keyboard's Send sends the reply (the artboard draws no
/// separate send button). Every value comes from `StoryViewerStyle`.
struct StoryReplyBar: View {
    let model: StoryViewerModel
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var model = model
        HStack(spacing: StoryViewerStyle.replyBarSpacing) {
            TextField(
                "",
                text: $model.replyText,
                prompt: Text(model.replyPlaceholder).foregroundStyle(StoryViewerStyle.replyPlaceholder)
            )
            .textFieldStyle(.plain)
            .font(StoryViewerStyle.replyFont)
            .foregroundStyle(StoryViewerStyle.chrome)
            .tint(StoryViewerStyle.chrome)
            .submitLabel(.send)
            .focused($isFocused)
            .onSubmit { Task { await model.sendReply() } }
            .padding(.horizontal, StoryViewerStyle.replyFieldPadding)
            .frame(height: StoryViewerStyle.replyFieldHeight)
            .overlay(
                RoundedRectangle(cornerRadius: StoryViewerStyle.replyFieldRadius)
                    .strokeBorder(StoryViewerStyle.replyFieldStroke, lineWidth: StoryViewerStyle.replyFieldBorder)
            )
            // The whole drawn capsule focuses the field, its side insets and the space around the line included.
            .contentShape(RoundedRectangle(cornerRadius: StoryViewerStyle.replyFieldRadius))
            .onTapGesture { isFocused = true }
            .accessibilityLabel(model.replyPlaceholder)
            .accessibilityIdentifier("story-viewer-reply-field")
            ForEach(Array(zip(StoryViewerModel.reactions, ["heart", "laugh", "fire"])), id: \.0) { emoji, name in
                Button {
                    Task { await model.react(emoji) }
                } label: {
                    Text(emoji)
                        .font(StoryViewerStyle.reactEmojiFont)
                        .frame(width: StoryViewerStyle.reactButtonSize, height: StoryViewerStyle.reactButtonSize)
                        .msgrPressFill(
                            StoryViewerStyle.reactButtonFill,
                            in: RoundedRectangle(cornerRadius: StoryViewerStyle.reactButtonRadius)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: StoryViewerStyle.reactButtonRadius))
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityLabel(StoryViewerPresenter.reactLabel(emoji))
                .accessibilityIdentifier("story-viewer-react-\(name)")
            }
        }
        .padding(.horizontal, StoryViewerStyle.replyBarInset)
        .padding(.bottom, StoryViewerStyle.replyBarBottom)
        .onChange(of: isFocused) { _, focused in
            model.setReplyFocused(focused)
        }
    }
}
