import SwiftUI

/// The store refused a reorder on the Chat folders screen (MSGR-11.50-IOS, `ChatListModel.folderReorderFailed`): a
/// status bar styled like the Undo toast (`FolderUndoToast`), at least 44 pt, that announces itself to VoiceOver when
/// it appears. It carries no action; the next successful move or leaving the screen removes it. Every visual value
/// comes from `ChatListStyle`, the copy from `ChatFoldersPresenter`.
struct FolderReorderFailedRow: View {
    var body: some View {
        Text(ChatFoldersPresenter.reorderFailedText)
            .font(ChatListStyle.bodyFont)
            .foregroundStyle(ChatListStyle.foldersToastText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: ChatListStyle.foldersToastHeight, alignment: .leading)
            .padding(.leading, ChatListStyle.foldersToastLeading)
            .padding(.trailing, ChatListStyle.foldersToastTrailing)
            .background(
                ChatListStyle.foldersToastFill,
                in: RoundedRectangle(cornerRadius: ChatListStyle.foldersToastCornerRadius, style: .continuous)
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("folders-reorder-failed")
            .onAppear {
                AccessibilityNotification.Announcement(ChatFoldersPresenter.reorderFailedText).post()
            }
    }
}
