import MsgrDesign
import MsgrStorage
import SwiftUI

/// The chat list's folder chip menu (MSGR-4.16-IOS, design/msgr/FolderMenu.dc.html): opening and closing it, and
/// the Delete folder sheet and Undo toast a delete from it raises. Split from ChatListView.swift to keep that file
/// within the length limits; every delete and undo still goes through `FolderStore`.
extension ChatListView {
    func openMenu(_ folder: ChatFolder) {
        guard model != nil else { return }
        menuFolderID = folder.id
    }

    @ViewBuilder
    func folderMenu(_ anchors: [String: Anchor<CGRect>]) -> some View {
        if let model, let folder = menuFolder, let anchor = anchors[folder.id] {
            GeometryReader { proxy in
                FolderChipMenu(
                    folder: folder,
                    chipFrame: proxy[anchor],
                    containerSize: proxy.size,
                    isSelected: model.filter == .folder(folder.id),
                    onEdit: { closeMenuAndEditFolders() },
                    onReorder: { closeMenuAndEditFolders() },
                    onDelete: {
                        menuFolderID = nil
                        deletingFromMenu = true
                        model.folderStore.requestDelete(folder)
                    },
                    onClose: { menuFolderID = nil }
                )
            }
        }
    }

    /// The folder whose menu is open, read fresh from the model (its current name and count).
    var menuFolder: ChatFolder? {
        guard let menuFolderID else { return nil }
        return model?.folders.first { $0.id == menuFolderID }
    }

    /// The toast of a deletion the chip menu made: only its copy, never the Chat folders screen's.
    var menuDeletionToast: FolderStore.Toast? {
        guard let toast = model?.folderStore.toast else { return nil }
        return toast.text == ChatFoldersPresenter.deletedToastKeptInAll(toast.folderName) ? toast : nil
    }

    func closeMenuAndEditFolders() {
        menuFolderID = nil
        onEditFolders()
    }

    /// The Delete folder sheet, only for a delete the chip menu raised (the Chat folders screen shows its own).
    @ViewBuilder
    var deleteSheet: some View {
        if deletingFromMenu, let folderStore = model?.folderStore, let pending = folderStore.pendingDelete {
            DeleteFolderSheet(
                folder: pending,
                onConfirm: {
                    try? folderStore.confirmDelete(toastText: ChatFoldersPresenter.deletedToastKeptInAll(pending.name))
                },
                onCancel: { folderStore.cancelDelete() }
            )
        }
    }

    /// The Undo toast, only for a deletion the chip menu made (its own copy), 12 pt above the tab bar.
    @ViewBuilder
    var undoToast: some View {
        if let folderStore = model?.folderStore, let toast = menuDeletionToast {
            FolderUndoToast(toast: toast, onUndo: { try? folderStore.undo() })
                .padding(.horizontal, ChatListStyle.folderMenuToastInset)
                .padding(.bottom, ChatListStyle.folderMenuToastInset)
        }
    }
}

/// One folder chip: 36 pt tall to the eye, 44 pt to the finger. The selected chip is filled with the accent fade,
/// with `onAccent` text, and carries the `.isSelected` trait; the others are outlined.
///
/// A user folder's chip also has `options` (MSGR-4.16-IOS): a 0.5 s long press and the "Folder options" VoiceOver
/// action open its menu. It reports its capsule's bounds for the menu's anchor. All chips paint their shared press
/// feedback at the capsule boundary.
struct FilterChip: View {
    struct Options {
        let folderID: String
        let isOpen: Bool
        let open: @MainActor () -> Void
    }

    let title: String
    let identifier: String
    let isSelected: Bool
    var options: Options?
    let action: () -> Void

    var body: some View {
        if let options {
            chip
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: ChatListStyle.folderLongPressDuration)
                        .onEnded { _ in options.open() }
                )
                .accessibilityAction(named: Text(ChatFoldersPresenter.folderOptionsAction)) { options.open() }
        } else {
            chip
        }
    }

    private var chip: some View {
        Button(action: action) {
            FolderChipLabel(
                title: title,
                isSelected: isSelected,
                isRinged: options?.isOpen == true,
                traceID: identifier
            )
            .anchorPreference(key: FolderChipAnchors.self, value: .bounds) { bounds in
                options.map { [$0.folderID: bounds] } ?? [:]
            }
            .frame(minHeight: ChatListStyle.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
