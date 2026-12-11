import MsgrDesign
import SwiftUI

/// The sheets the iPad split view presents over the chat list column (MSGR-32.12-IOS): the sidebar's New folder row and
/// the column's New message button each set one on the shell's state, and the shell shows `ChatListSheetView` for it.
public enum ChatListSheet: String, Identifiable, Equatable, Sendable {
    /// The existing create flow (`NewFolderSheet`, MSGR-4.18-IOS).
    case newFolder
    /// The existing New message sheet (`NewMessageSheet`), the seam MSGR-32.6-IOS restyles.
    case newMessage

    public var id: String {
        rawValue
    }
}

/// The content of a `ChatListSheet`: it wraps the EXISTING internal `NewFolderSheet` / `NewMessageSheet` unchanged, so
/// the split view and the compact chat list present the same flows over the same model. `onOpened` is the New message
/// sheet's "a conversation was opened" hand-off (the shell selects that chat in the conversation column).
public struct ChatListSheetView: View {
    private let sheet: ChatListSheet
    private let model: ChatListModel?
    private let onOpened: @MainActor (String) -> Void

    public init(sheet: ChatListSheet, model: ChatListModel?, onOpened: @escaping @MainActor (String) -> Void) {
        self.sheet = sheet
        self.model = model
        self.onOpened = onOpened
    }

    public var body: some View {
        switch sheet {
        case .newFolder:
            NewFolderSheet(model: model)
                .msgrTestFrame("chat-list-sheet-new-folder")
        case .newMessage:
            NewMessageSheet(model: model, onOpened: onOpened)
                .msgrTestFrame("chat-list-sheet-new-message")
        }
    }
}
