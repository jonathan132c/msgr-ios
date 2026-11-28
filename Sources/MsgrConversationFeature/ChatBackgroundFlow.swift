import SwiftUI
#if os(iOS)
    import PhotosUI
#endif

/// The change-chat-background flow (MSGR-29.2-IOS): a confirmation dialog titled "Change chat background" with Choose
/// photo (`chat-background-choose-photo`), Remove photo (`chat-background-remove`, only while a background is set) and
/// Cancel. Choose photo presents the system photo picker (`PhotosPicker`, images only — out of process, so no
/// photo-library permission; iOS only, like Add attachment's Photo Library) and hands the picked bytes to
/// `ConversationModel.setChatBackground`; a DEBUG UI-test launch that installed `ChatBackgroundUITestPick.photo` picks
/// that photo instead, through the same call. The flow is up while `model.isChatBackgroundFlowPresented`.
struct ChatBackgroundFlow: ViewModifier {
    @Bindable var model: ConversationModel

    #if os(iOS)
        @State private var showsPicker = false
        @State private var pickedItem: PhotosPickerItem?
    #endif

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                ConversationPresenter.changeChatBackgroundTitle,
                isPresented: $model.isChatBackgroundFlowPresented,
                titleVisibility: .visible
            ) {
                Button(ConversationPresenter.chooseChatBackgroundTitle, action: choosePhoto)
                    .accessibilityIdentifier("chat-background-choose-photo")
                if model.canRemoveChatBackground {
                    Button(ConversationPresenter.removeChatBackgroundTitle, role: .destructive) {
                        model.removeChatBackground()
                    }
                    .accessibilityIdentifier("chat-background-remove")
                }
                Button("Cancel", role: .cancel) {}
            }
        #if os(iOS)
            .photosPicker(isPresented: $showsPicker, selection: $pickedItem, matching: .images)
            .onChange(of: pickedItem) { _, item in
                guard let item else { return }
                pickedItem = nil
                Task { await pick(item) }
            }
        #endif
    }

    /// Presents the photo picker — or, in a DEBUG UI-test launch that installed one, picks
    /// `ChatBackgroundUITestPick.photo` directly.
    private func choosePhoto() {
        #if DEBUG
            if let fixture = ChatBackgroundUITestPick.photo {
                model.setChatBackground(fixture)
                return
            }
        #endif
        #if os(iOS)
            showsPicker = true
        #endif
    }

    #if os(iOS)
        private func pick(_ item: PhotosPickerItem) async {
            guard let data = try? await item.loadTransferable(type: Data.self) else { return }
            model.setChatBackground(data)
        }
    #endif
}

#if DEBUG
    /// DEBUG builds only (MSGR-29.2-IOS): XCUITest cannot drive the out-of-process photo picker, so a UI-test launch
    /// with `-msgr-ui-test-chat-background-pick` installs a photo here and Choose photo picks it at once — through the
    /// same `ConversationModel.setChatBackground` path a real pick takes (the `AttachmentMenuUITestPick` pattern). nil
    /// in every other launch, and compiled out of Release.
    @MainActor
    public enum ChatBackgroundUITestPick {
        /// The photo Choose photo picks instead of presenting the picker; nil presents the picker.
        public static var photo: Data?
    }
#endif
