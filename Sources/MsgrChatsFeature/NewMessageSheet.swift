import MsgrDesign
import MsgrStorage
import SwiftUI

/// The New message sheet: a Username field (`nickname.NN`) and Find (MSGR-4.9-IOS), which looks the username up through
/// `ChatListModel.openConversation(username:)` and opens (creating when needed) the conversation with its account; an
/// unknown username reads "No one has that username" beneath the field. Find is enabled once the field holds text, the
/// launch has a lookup and none is in flight. The typed name is never logged. Find contacts (MSGR-2.9-IOS) pushes the
/// contact-discovery screen when this launch has discovery; the Contacts prompt is asked for only there, on Continue,
/// never by opening this sheet. DEBUG builds only add a developer field
/// that opens the direct conversation for a pasted aci; Release builds never compile it.
struct NewMessageSheet: View {
    let model: ChatListModel?
    let onOpened: @MainActor (String) -> Void

    @State private var username = ""
    @State private var isLookingUp = false
    @State private var lookupMessage: String?
    @State private var findContacts: FindContactsModel?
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
                    .onSubmit(find)
                    .onChange(of: username) { lookupMessage = nil }
                if let lookupMessage {
                    Text(lookupMessage)
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.errorText)
                        .accessibilityIdentifier("new-message-lookup-error")
                } else {
                    Text("Enter their username, with its two digits.")
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.requestSubtitle)
                }
                if model?.canFindContacts == true {
                    Button {
                        findContacts = model?.makeFindContacts()
                    } label: {
                        Label("Find contacts", systemImage: "person.crop.circle.badge.magnifyingglass")
                            .font(ChatListStyle.bodySemiBoldFont)
                            .frame(maxWidth: .infinity, minHeight: ChatListStyle.minHitTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ChatListStyle.selectedChipFill)
                    .accessibilityIdentifier("new-message-find-contacts")
                }
                #if DEBUG
                    developerSection
                #endif
                Spacer(minLength: 0)
            }
            .padding(ChatListStyle.screenPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ChatListStyle.screenBackground.ignoresSafeArea())
            .navigationTitle("New message")
            .navigationDestination(isPresented: Binding(
                get: { findContacts != nil },
                set: {
                    if !$0 {
                        findContacts = nil
                    }
                }
            )) {
                if let findContacts {
                    FindContactsView(model: findContacts) { conversationID in
                        dismiss()
                        onOpened(conversationID)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Find", action: find)
                        .disabled(!canFind)
                        .accessibilityIdentifier("new-message-find")
                }
            }
        }
        .tint(ChatListStyle.selectedChipFill)
    }

    private var canFind: Bool {
        guard let model, model.canLookUpUsernames, !isLookingUp else { return false }
        return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func find() {
        guard canFind, let model else { return }
        let typed = username
        isLookingUp = true
        lookupMessage = nil
        Task {
            let outcome = await model.openConversation(username: typed)
            isLookingUp = false
            if case let .opened(conversationID) = outcome {
                dismiss()
                onOpened(conversationID)
            } else {
                lookupMessage = outcome.message
            }
        }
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
