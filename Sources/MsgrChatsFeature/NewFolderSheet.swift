import MsgrDesign
import MsgrStorage
import SwiftUI

/// The folder name sheet: a name field and Create (New folder) or Save (Edit <name>, MSGR-4.18-IOS, prefilled with the
/// folder's name). A blank name or one another folder already has (case-insensitively) is refused inline; success
/// dismisses, and the chip row and the Chat folders screen follow from the observation. Both modes are the same sheet,
/// with the same field and error identifiers.
struct NewFolderSheet: View {
    /// What saving does.
    enum Mode: Equatable, Identifiable {
        /// Creates a folder at the end of the chip row.
        case create
        /// Renames this folder.
        case rename(ChatFolder)

        var id: String {
            switch self {
            case .create: "create"
            case let .rename(folder): "rename-\(folder.id)"
            }
        }

        var title: String {
            switch self {
            case .create: "New folder"
            case let .rename(folder): "Edit \(folder.name)"
            }
        }

        var confirmTitle: String {
            switch self {
            case .create: "Create"
            case .rename: "Save"
            }
        }

        var initialName: String {
            switch self {
            case .create: ""
            case let .rename(folder): folder.name
            }
        }
    }

    let model: ChatListModel?
    let mode: Mode

    @State private var name: String
    @State private var failure: MsgrStorageError?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(model: ChatListModel?, mode: Mode = .create) {
        self.model = model
        self.mode = mode
        _name = State(initialValue: mode.initialName)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: ChatListStyle.sectionSpacing) {
                SheetField(placeholder: "Folder name", text: $name, identifier: "new-folder-name")
                if let failure {
                    Text(Self.message(for: failure, mode: mode))
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.errorText)
                        .accessibilityIdentifier("new-folder-error")
                }
                Spacer(minLength: 0)
            }
            .padding(ChatListStyle.screenPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ChatListStyle.screenBackground.ignoresSafeArea())
            .navigationTitle(mode.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetToolbarButton(title: "Cancel") { dismiss() }
                        .accessibilityIdentifier("new-folder-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    SheetToolbarButton(title: mode.confirmTitle, action: save)
                        .accessibilityIdentifier("new-folder-create")
                }
            }
        }
        .tint(ChatListStyle.accent)
    }

    private func save() {
        guard let model else { return }
        do throws(MsgrStorageError) {
            switch mode {
            case .create:
                try model.createFolder(name: name)
            case let .rename(folder):
                try model.renameFolder(id: folder.id, to: name)
            }
            dismiss()
        } catch {
            failure = error
        }
    }

    static func message(for error: MsgrStorageError, mode: Mode = .create) -> String {
        switch error {
        case .invalidFolderName: "Enter a folder name."
        case .folderNameTaken: "A folder with that name already exists."
        default: mode == .create ? "The folder could not be created." : "The folder could not be renamed."
        }
    }
}

/// A sheet toolbar's always-enabled text button (Cancel, Create / Save). `MsgrPressStyle` neither tints nor dims, so
/// the label takes the accent itself, as the system toolbar button drew it. The label is framed at the 44 pt minimum
/// hit target, like the New message sheet's Find button, so the press fill and the tap area cover the whole target,
/// and its title never wraps or truncates (`SheetToolbarLabel`, MSGR-27.19-IOS).
struct SheetToolbarButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SheetToolbarLabel(title: title)
        }
        .buttonStyle(MsgrPressStyle())
        .foregroundStyle(ChatListStyle.accent)
    }
}

/// A sheet toolbar button's title (`SheetToolbarButton`'s, and the New message sheet's Find), framed at the 44 pt
/// minimum hit target. MSGR-27.19-IOS: the title stays on one line, whole — the toolbar offers a narrow width the
/// 44 pt frame used to pass on, so "Cancel" wrapped and hyphenated; `fixedSize` refuses that proposal, so the frame —
/// and with it the press fill and the tap area — grows to the title's own width instead (never below 44 pt).
struct SheetToolbarLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .lineLimit(1)
            .frame(minWidth: ChatListStyle.minHitTarget, minHeight: ChatListStyle.minHitTarget)
            .contentShape(Rectangle())
            .fixedSize(horizontal: true, vertical: false)
    }
}

/// A single-line text field on the search field's surface, at least 44 pt tall.
struct SheetField: View {
    let placeholder: String
    @Binding var text: String
    let identifier: String

    var body: some View {
        TextField(
            placeholder,
            text: $text,
            prompt: Text(placeholder).foregroundStyle(ChatListStyle.searchPlaceholder)
        )
        .font(ChatListStyle.bodyFont)
        .foregroundStyle(ChatListStyle.searchText)
        .autocorrectionDisabled()
        .padding(.horizontal, ChatListStyle.searchHorizontalPadding)
        .frame(minHeight: ChatListStyle.searchHeight)
        .background(
            ChatListStyle.searchBackground,
            in: RoundedRectangle(cornerRadius: ChatListStyle.searchCornerRadius, style: .continuous)
        )
        .accessibilityIdentifier(identifier)
    }
}
