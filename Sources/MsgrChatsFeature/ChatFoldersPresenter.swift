import Foundation
import MsgrStorage

/// Every string the Chat folders screen shows (MSGR-4.18-IOS, design/msgr/Folders.dc.html), in one place so
/// `ChatFoldersPresenterTests` pins the exact copy the acceptance criteria name.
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
}
