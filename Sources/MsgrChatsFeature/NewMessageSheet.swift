import MsgrDesign
import MsgrStorage
import SwiftUI

/// The New message sheet: a Username field (`nickname.NN`). Resolving a username needs the lookup MSGR-4.9-IOS adds,
/// so until then the field is present and its Find action disabled. DEBUG builds only add a developer field that opens
/// (creating when needed) the direct conversation for a pasted aci; Release builds never compile it.
struct NewMessageSheet: View {
    let model: ChatListModel?
    let onOpened: @MainActor (String) -> Void

    @State private var username = ""
    #if DEBUG
        @State private var developerAci = ""
        @State private var aciRefused = false
    #endif
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: ChatListStyle.sectionSpacing) {
                SheetField(placeholder: "nickname.NN", text: $username, identifier: "new-message-username")
                Text("Finding someone by username arrives in a later update.")
                    .font(ChatListStyle.captionFont)
                    .foregroundStyle(ChatListStyle.requestSubtitle)
                #if DEBUG
                    developerSection
                #endif
                Spacer(minLength: 0)
            }
            .padding(ChatListStyle.screenPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ChatListStyle.screenBackground.ignoresSafeArea())
            .navigationTitle("New message")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // Username lookup lands with MSGR-4.9-IOS.
                    Button("Find") {}
                        .disabled(true)
                        .accessibilityIdentifier("new-message-find")
                }
            }
        }
        .tint(ChatListStyle.selectedChipFill)
    }

    #if DEBUG
        private var developerSection: some View {
            VStack(alignment: .leading, spacing: ChatListStyle.chipSpacing) {
                SheetField(placeholder: "Developer: ACI", text: $developerAci, identifier: "new-message-developer-aci")
                Button("Open", action: openDeveloperAci)
                    .font(ChatListStyle.bodySemiBoldFont)
                    .frame(minHeight: ChatListStyle.minHitTarget)
                    .disabled(model == nil)
                    .accessibilityIdentifier("new-message-developer-open")
                if aciRefused {
                    Text("That is not an ACI.")
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.errorText)
                        .accessibilityIdentifier("new-message-error")
                }
            }
        }

        private func openDeveloperAci() {
            guard let model else { return }
            do throws(MsgrStorageError) {
                let id = try model.openDirectConversation(aci: developerAci)
                dismiss()
                onOpened(id)
            } catch {
                aciRefused = true
            }
        }
    #endif
}
