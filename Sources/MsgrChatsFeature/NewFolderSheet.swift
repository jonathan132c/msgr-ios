import MsgrDesign
import MsgrStorage
import SwiftUI

/// The New folder sheet: a name field and Create. A blank name or one an existing folder already has
/// (case-insensitively) is refused inline; success dismisses, and the new chip appears from the observation.
struct NewFolderSheet: View {
    let model: ChatListModel?

    @State private var name = ""
    @State private var failure: MsgrStorageError?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: ChatListStyle.sectionSpacing) {
                SheetField(placeholder: "Folder name", text: $name, identifier: "new-folder-name")
                if let failure {
                    Text(Self.message(for: failure))
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.errorText)
                        .accessibilityIdentifier("new-folder-error")
                }
                Spacer(minLength: 0)
            }
            .padding(ChatListStyle.screenPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ChatListStyle.screenBackground.ignoresSafeArea())
            .navigationTitle("New folder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .accessibilityIdentifier("new-folder-create")
                }
            }
        }
        .tint(ChatListStyle.selectedChipFill)
    }

    private func create() {
        guard let model else { return }
        do throws(MsgrStorageError) {
            try model.createFolder(name: name)
            dismiss()
        } catch {
            failure = error
        }
    }

    static func message(for error: MsgrStorageError) -> String {
        switch error {
        case .invalidFolderName: "Enter a folder name."
        case .folderNameTaken: "A folder with that name already exists."
        default: "The folder could not be created."
        }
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
