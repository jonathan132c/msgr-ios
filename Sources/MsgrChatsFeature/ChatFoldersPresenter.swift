import Foundation
import MsgrStorage

/// Every string the Chat folders screen shows (MSGR-4.18-IOS; Delete, its sheet and Undo MSGR-4.15-IOS;
/// design/msgr/Folders.dc.html) and the folder chip's options menu (MSGR-4.16-IOS, design/msgr/FolderMenu.dc.html),
/// in one place so `ChatFoldersPresenterTests` pins the exact copy the acceptance criteria name.
enum ChatFoldersPresenter {
    static let title = "Chat folders"
    static let backLabel = "Back to chats"
    static let intro = "Drag to reorder. Deleting a folder never deletes the chats in it."
    static let createTitle = "Create folder"

    /// The two built-in rows: never movable, never renamed, never removed, so they carry no action.
    static let allChatsName = "All chats"
    static let allChatsDetail = "Always first, can't be removed"
    static let unreadName = "Unread"
    static let unreadDetail = "Built-in filter, can't be removed"

    /// A user folder's subtitle: its chat count ("6 chats", "1 chat").
    static func countText(_ count: Int) -> String {
        count == 1 ? "1 chat" : "\(count) chats"
    }

    /// What VoiceOver reads for a row's text: "Work, 6 chats".
    static func rowLabel(name: String, detail: String) -> String {
        "\(name), \(detail)"
    }

    static func reorderLabel(_ folder: ChatFolder) -> String {
        "Reorder \(folder.name)"
    }

    static func editLabel(_ folder: ChatFolder) -> String {
        "Edit \(folder.name)"
    }

    // MARK: Delete and Undo (MSGR-4.15-IOS)

    static func deleteLabel(_ folder: ChatFolder) -> String {
        "Delete \(folder.name)"
    }

    /// The confirmation sheet's title: `Delete "Work"?`.
    static func confirmTitle(_ name: String) -> String {
        "Delete \"\(name)\"?"
    }

    static let confirmBody = "The folder is removed. Its chats stay in All chats."
    /// The sheet's destructive button (and the sheet's accessibility name, as the artboard's `aria-label`).
    static let confirmAction = "Delete folder"
    static let cancel = "Cancel"

    /// The Undo toast's line on this screen: `Deleted "Work"`.
    static func deletedToast(_ name: String) -> String {
        "Deleted \"\(name)\""
    }

    static let undo = "Undo"

    // MARK: The folder chip's options menu (MSGR-4.16-IOS, design/msgr/FolderMenu.dc.html)

    /// The VoiceOver action on a user folder chip that opens its menu without the long press.
    static let folderOptionsAction = "Folder options"
    static let menuEdit = "Edit folder"
    static let menuReorder = "Reorder folders"
    static let menuDelete = "Delete folder"
    /// The scrim's name (the artboard's `aria-label`).
    static let menuClose = "Close folder options"

    /// The menu's name: `Work folder options`.
    static func menuLabel(_ name: String) -> String {
        "\(name) folder options"
    }

    /// The Undo toast's line after a delete from the chip menu: `Deleted "Work". Chats kept in All.`
    static func deletedToastKeptInAll(_ name: String) -> String {
        "Deleted \"\(name)\". Chats kept in All."
    }

    // MARK: Reorder failure (MSGR-11.50-IOS)

    /// Shown when the store refused a reorder, so a drag that snaps back is never silent.
    static let reorderFailedText = "Couldn't move the folder. Try again."
}
