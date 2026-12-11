import MsgrStorage

/// One row of the iPad sidebar's Folders section (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html): a chat filter with its
/// title and chat count. Built only by `ChatListModel.sidebarFolders`, so the order, titles and counts are one pure,
/// tested rule shared by the view and the hosted tests.
public struct SidebarFolder: Equatable, Sendable, Identifiable {
    /// Stable across renames: "all-chats", "unread", or "folder-<folders.id>".
    public let id: String
    /// "All chats", the folder's name, or "Unread".
    public let title: String
    /// How many chats the row's filter lists, unfiltered by search.
    public let count: Int
    /// What selecting the row sets on the chat list (`ChatListModel.select`).
    public let filter: ChatFilter
    /// The row's UI-test identifier: `sidebar-all-chats`, `sidebar-folder-<name>`, `sidebar-unread`.
    public let identifier: String
}

public extension ChatListModel {
    /// The sidebar's Folders section in the artboard's order: All chats, then the user folders in their stored
    /// position order, then Unread — each with its count (the All and Unread counts come from the same snapshot as the
    /// rows, `ChatListSnapshot.allChatsCount` / `unreadChatsCount`; a folder's from `ChatFolder.chatCount`).
    var sidebarFolders: [SidebarFolder] {
        var rows = [
            SidebarFolder(
                id: "all-chats", title: "All chats", count: allChatsCount, filter: .all,
                identifier: "sidebar-all-chats"
            ),
        ]
        for folder in folders.sorted(by: { $0.position < $1.position }) {
            rows.append(
                SidebarFolder(
                    id: "folder-\(folder.id)", title: folder.name, count: folder.chatCount,
                    filter: .folder(folder.id), identifier: "sidebar-folder-\(folder.name)"
                )
            )
        }
        rows.append(
            SidebarFolder(
                id: "unread", title: "Unread", count: unreadChatsCount, filter: .unread,
                identifier: "sidebar-unread"
            )
        )
        return rows
    }

    /// The chat list column's title: the selected filter's own name ("All chats" by default, the folder's name for a
    /// folder, "Unread"). A folder that no longer exists reads "All chats", as the list falls back to All.
    var columnTitle: String {
        sidebarFolders.first { $0.filter == filter }?.title ?? "All chats"
    }
}
