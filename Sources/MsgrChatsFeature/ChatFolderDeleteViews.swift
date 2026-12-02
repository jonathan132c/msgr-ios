import MsgrDesign
import MsgrStorage
import SwiftUI

/// The Delete folder confirmation (MSGR-4.15-IOS), laid out as design/msgr/Folders.dc.html's dialog: the screen dimmed
/// by `scrim`, and a bottom sheet on `surface` (rounded 28 pt at the top) holding `Delete "<name>"?` in the display
/// face, the body copy, the destructive Delete folder (the warn fade) and Cancel (`surface2`), both 52 pt. It only
/// calls back; `FolderStore` does the deleting.
///
/// MSGR-11.51-IOS: a hand-built overlay gets none of a system sheet's ways out, so it adds them itself, both routed to
/// `onCancel` (which writes nothing): a tap on the scrim above the sheet and VoiceOver's escape gesture (the
/// two-finger Z) on the modal sheet. The scrim stays hidden from VoiceOver so focus stays inside the modal sheet.
struct DeleteFolderSheet: View {
    let folder: ChatFolder
    let onConfirm: @MainActor () -> Void
    let onCancel: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack(alignment: .bottom) {
            Button(action: onCancel) {
                MsgrColor.transparent
                    .msgrPressFill(ChatListStyle.foldersSheetScrim, in: Rectangle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .ignoresSafeArea()
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ChatListStyle.foldersSheetGap) {
                Text(ChatFoldersPresenter.confirmTitle(folder.name))
                    .font(ChatListStyle.foldersSheetTitleFont)
                    .foregroundStyle(ChatListStyle.foldersSheetTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("delete-folder-title")
                Text(ChatFoldersPresenter.confirmBody)
                    .font(ChatListStyle.bodyFont)
                    .foregroundStyle(ChatListStyle.foldersSheetBody)
                    .lineSpacing(ChatListStyle.foldersIntroLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("delete-folder-body")
                SheetButton(
                    title: ChatFoldersPresenter.confirmAction,
                    fill: ChatListStyle.foldersConfirmFill,
                    text: ChatListStyle.foldersConfirmText,
                    identifier: "delete-folder-confirm",
                    action: onConfirm
                )
                SheetButton(
                    title: ChatFoldersPresenter.cancel,
                    fill: ChatListStyle.foldersCancelFill,
                    text: ChatListStyle.foldersCancelText,
                    identifier: "delete-folder-cancel",
                    action: onCancel
                )
            }
            .padding(.top, ChatListStyle.foldersSheetTopPadding)
            .padding(.horizontal, ChatListStyle.screenPadding)
            .padding(.bottom, ChatListStyle.foldersSheetBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: ChatListStyle.foldersSheetCornerRadius,
                    topTrailingRadius: ChatListStyle.foldersSheetCornerRadius,
                    style: .continuous
                )
                .fill(ChatListStyle.foldersSheetBackground)
                .ignoresSafeArea(edges: .bottom)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ChatFoldersPresenter.confirmAction)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("delete-folder-sheet")
            .accessibilityAction(.escape) { onCancel() }
        }
    }
}

/// A full-width 52 pt sheet button: a flat token (Cancel) or the warn fade (Delete folder, MSGR-27.8-IOS).
private struct SheetButton: View {
    let title: String
    let fill: any ShapeStyle
    let text: Color
    let identifier: String
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ChatListStyle.bodySemiBoldFont)
                .foregroundStyle(text)
                .frame(maxWidth: .infinity, minHeight: ChatListStyle.foldersSheetButtonHeight)
                .msgrPressFill(
                    fill,
                    in: RoundedRectangle(cornerRadius: ChatListStyle.foldersSheetButtonCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(identifier)
    }
}

/// The Undo toast (MSGR-4.15-IOS, the artboard's `role="status"` bar): a 52 pt `surface2` bar with the toast's line
/// and an accent Undo at least 44 pt tall. It is shown only while `FolderStore.toast` is set and announces itself to
/// VoiceOver when it appears.
struct FolderUndoToast: View {
    let toast: FolderStore.Toast
    let onUndo: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: ChatListStyle.foldersToastGap) {
            Text(toast.text)
                .font(ChatListStyle.bodyFont)
                .foregroundStyle(ChatListStyle.foldersToastText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("folders-toast-text")
            Button(action: onUndo) {
                Text(ChatFoldersPresenter.undo)
                    .font(ChatListStyle.bodySemiBoldFont)
                    .foregroundStyle(ChatListStyle.foldersUndo)
                    .padding(.horizontal, ChatListStyle.foldersUndoPadding)
                    .frame(minWidth: ChatListStyle.minHitTarget, minHeight: ChatListStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(raised: ChatListStyle.surface2PressFill))
            .accessibilityIdentifier("folders-undo")
        }
        .padding(.leading, ChatListStyle.foldersToastLeading)
        .padding(.trailing, ChatListStyle.foldersToastTrailing)
        .frame(minHeight: ChatListStyle.foldersToastHeight)
        .background(
            ChatListStyle.foldersToastFill,
            in: RoundedRectangle(cornerRadius: ChatListStyle.foldersToastCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("folders-toast")
        .onAppear {
            AccessibilityNotification.Announcement(toast.text).post()
        }
    }
}
