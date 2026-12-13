import MsgrDesign
import SwiftUI

/// The sheets the iPad split view presents over the chat list column (MSGR-32.12-IOS): the sidebar's New folder row and
/// the column's New message button each set one on the shell's state, and the shell shows `ChatListSheetView` for it.
public enum ChatListSheet: String, Identifiable, Equatable, Sendable {
    /// The existing create flow (`NewFolderSheet`, MSGR-4.18-IOS).
    case newFolder
    /// New message: the regular-width form sheet (MSGR-32.6-IOS), `NewMessageSheet` otherwise.
    case newMessage

    public var id: String {
        rawValue
    }
}

/// The content of a `ChatListSheet`: `NewFolderSheet` unchanged, and for New message the 540 × 660 pt form sheet
/// (`NewMessageFormSheet`, MSGR-32.6-IOS) at regular width, else the existing `NewMessageSheet` unchanged, so the
/// split view and the compact chat list present the same flows over the same model. The size class alone decides
/// (never the device idiom) — the PRESENTING view's, passed in as `presentingSizeClass`: iPadOS gives a sheet's own
/// content a compact horizontal size class, so reading the environment inside the sheet would always pick the compact
/// sheet on a real iPad. `onOpened` is the New message sheet's "a conversation was opened" hand-off (the shell selects
/// that chat in the conversation column).
public struct ChatListSheetView: View {
    private let sheet: ChatListSheet
    private let model: ChatListModel?
    private let presentingSizeClass: UserInterfaceSizeClass?
    private let onOpened: @MainActor (String) -> Void

    public init(
        sheet: ChatListSheet,
        model: ChatListModel?,
        presentingSizeClass: UserInterfaceSizeClass?,
        onOpened: @escaping @MainActor (String) -> Void
    ) {
        self.sheet = sheet
        self.model = model
        self.presentingSizeClass = presentingSizeClass
        self.onOpened = onOpened
    }

    public var body: some View {
        switch sheet {
        case .newFolder:
            NewFolderSheet(model: model)
                .msgrTestFrame("chat-list-sheet-new-folder")
        case .newMessage:
            if presentingSizeClass == .regular {
                NewMessageFormSheet(model: model, onOpened: onOpened)
                    .newMessageFormSheetPresentation()
                    .msgrTestFrame("chat-list-sheet-new-message")
            } else {
                NewMessageSheet(model: model, onOpened: onOpened)
                    .msgrTestFrame("chat-list-sheet-new-message")
            }
        }
    }
}

extension View {
    /// The New message form sheet's presentation (MSGR-32.6-IOS): sized to its 540 × 660 pt content (`.fitted`,
    /// iOS 18 / macOS 15 and later — earlier systems keep their default sheet around the same fixed-size content),
    /// the 24 pt corner radius and the `--bg` backing, over the system's own dimming scrim.
    @ViewBuilder
    func newMessageFormSheetPresentation() -> some View {
        if #available(iOS 18, macOS 15, *) {
            presentationSizing(.fitted)
                .presentationCornerRadius(NewMessageSheetStyle.cornerRadius)
                .presentationBackground(NewMessageSheetStyle.background)
        } else {
            presentationCornerRadius(NewMessageSheetStyle.cornerRadius)
                .presentationBackground(NewMessageSheetStyle.background)
        }
    }
}
