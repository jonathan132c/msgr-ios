import MsgrDesign
import SwiftUI
#if os(iOS)
    import PhotosUI
#endif

/// A background hold offers Choose and Remove. Both Choose and the overflow entry present the same image picker.
struct ChatBackgroundFlow: ViewModifier {
    @Bindable var model: ConversationModel

    #if os(iOS)
        @State private var pickedItem: PhotosPickerItem?
    #endif

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                ConversationPresenter.changeChatBackgroundTitle,
                isPresented: $model.isChatBackgroundFlowPresented,
                titleVisibility: .visible
            ) {
                Button(ConversationPresenter.chooseChatBackgroundTitle, action: model.chooseChatBackgroundPhoto)
                    .accessibilityIdentifier("chat-background-choose-photo")
                removePhoto
                Button("Cancel", role: .cancel) {}
            }
        #if os(iOS)
            .sheet(isPresented: $model.isChatBackgroundPickerPresented) {
                VStack {
                    #if DEBUG
                        if let fixture = ChatBackgroundUITestPick.photo {
                            Button("Select fixture photo") {
                                model.setChatBackground(fixture)
                            }
                            .accessibilityIdentifier("chat-background-picker-fixture")
                        } else {
                            photoPicker
                        }
                    #else
                        photoPicker
                    #endif
                    if model.canRemoveChatBackground {
                        Button(role: .destructive, action: model.removeChatBackground) {
                            pickerLabel(ConversationPresenter.removeChatBackgroundTitle)
                        }
                        .accessibilityIdentifier("chat-background-remove")
                    }
                    Button(role: .cancel) { model.isChatBackgroundPickerPresented = false } label: {
                        pickerLabel("Cancel")
                    }
                }
                .buttonStyle(MsgrPressStyle())
            }
            .onChange(of: pickedItem) { _, item in
                guard let item else { return }
                pickedItem = nil
                model.loadChatBackground { try await item.loadTransferable(type: ChatBackgroundFile.self) }
            }
        #endif
    }

    #if os(iOS)
        private var photoPicker: some View {
            PhotosPicker(ConversationPresenter.chooseChatBackgroundTitle, selection: $pickedItem, matching: .images)
                .photosPickerStyle(.inline)
                .accessibilityIdentifier("chat-background-photo-picker")
        }

        private func pickerLabel(_ title: String) -> some View {
            Text(title)
                .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
        }
    #endif

    @ViewBuilder
    private var removePhoto: some View {
        if model.canRemoveChatBackground {
            Button(ConversationPresenter.removeChatBackgroundTitle, role: .destructive) {
                model.removeChatBackground()
            }
            .accessibilityIdentifier("chat-background-remove")
        }
    }
}

/// The line under the conversation header: the pending change's progress, named for its latest action, or that the
/// latest change failed (MSGR-11.202-IOS) — never a message-list row, so a reader of older messages still sees it.
struct ChatBackgroundStatus: View {
    let model: ConversationModel

    var body: some View {
        // VoiceOver does not read inserted text by itself (the MSGR-11.32-IOS pattern): `ConversationView` announces
        // the failure, since this view exists only while it has a line to show.
        if model.isChatBackgroundLoading {
            let removing = model.isChatBackgroundRemoving
            ProgressView(ConversationPresenter.chatBackgroundProgressText(removing: removing))
                .font(ConversationStyle.captionFont)
        } else if model.chatBackgroundFailed {
            // MSGR-29.3-IOS: the line carries its own ≥ 44 pt Dismiss, so it never waits for another interaction.
            HStack(spacing: 0) {
                Text(ConversationPresenter.chatBackgroundFailedText)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(ConversationStyle.systemText)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("conversation-chat-background-failed")
                Button(action: model.dismissChatBackgroundFailure) {
                    Text(ConversationPresenter.chatBackgroundFailedDismissTitle)
                        .font(ConversationStyle.captionFont)
                        .foregroundStyle(ConversationStyle.accentTint)
                        .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(ConversationPresenter.chatBackgroundFailedDismissLabel)
                .accessibilityIdentifier("conversation-chat-background-failed-dismiss")
            }
        }
    }
}

#if DEBUG
    /// The fixture offered inside the iOS picker or applied by Choose photo on platforms without a picker.
    @MainActor
    public enum ChatBackgroundUITestPick {
        public static var photo: Data?
        /// Whether the decoded background exposes its `conversation-background-image` test marker (MSGR-29.3-IOS:
        /// also in a launch that keeps the real system picker).
        public static var exposesMarker = false
    }
#endif
