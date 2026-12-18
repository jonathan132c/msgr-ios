import MsgrDesign
import SwiftUI

/// One action row of the form sheet (New group, Find by username, Find by phone number): a 56 pt row with a 40 pt tile
/// on the neutral fade holding a 20 pt glyph, then the label in Hanken 600. It presses through `MsgrPressStyle`.
struct NewMessageActionRow: View {
    let title: String
    let symbol: String
    let identifier: String
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: NewMessageSheetStyle.rowGap) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: NewMessageSheetStyle.tileIconSize, height: NewMessageSheetStyle.tileIconSize)
                    .foregroundStyle(NewMessageSheetStyle.actionTileInk)
                    .frame(width: NewMessageSheetStyle.tileSize, height: NewMessageSheetStyle.tileSize)
                    .background(NewMessageSheetStyle.actionTileFill, in: NewMessageSheetStyle.tileShape)
                    .accessibilityHidden(true)
                Text(title)
                    .font(NewMessageSheetStyle.rowFont)
                    .foregroundStyle(NewMessageSheetStyle.rowInk)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NewMessageSheetStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: NewMessageSheetStyle.rowHeight, alignment: .leading)
            .contentShape(NewMessageSheetStyle.rowShape)
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityIdentifier(identifier)
        .msgrTestAction(identifier, perform: action)
    }
}

/// One contact row: a 40 pt initials tile on the contact's avatar tint, the name in Hanken 600 and, when a username is
/// known, its "@handle" beneath in the muted caption. A tap opens that contact's conversation.
struct NewMessageContactRow: View {
    let contact: NewMessageContact
    let action: @MainActor () -> Void

    var body: some View {
        let identifier = "new-message-contact-\(contact.id)"
        let tint = NewMessageSheetStyle.tint(forIndex: contact.tintIndex)
        Button(action: action) {
            HStack(spacing: NewMessageSheetStyle.rowGap) {
                Text(contact.initials)
                    .font(NewMessageSheetStyle.initialsFont)
                    .foregroundStyle(tint.foreground)
                    .frame(width: NewMessageSheetStyle.tileSize, height: NewMessageSheetStyle.tileSize)
                    .background(tint.background, in: NewMessageSheetStyle.tileShape)
                    .accessibilityHidden(true)
                    // MSGR-33.7-IOS: outside the tile's hidden modifier, so the dot stays its own element.
                    .msgrScreenshotWarningDot(
                        contact.screenshotsAllowed,
                        avatarSize: NewMessageSheetStyle.tileSize,
                        identifier: "new-message-screenshot-dot-\(contact.id)"
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(contact.name)
                        .font(NewMessageSheetStyle.rowFont)
                        .foregroundStyle(NewMessageSheetStyle.rowInk)
                    if let handle = contact.handle {
                        Text(handle)
                            .font(NewMessageSheetStyle.handleFont)
                            .foregroundStyle(NewMessageSheetStyle.handleInk)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NewMessageSheetStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: NewMessageSheetStyle.rowHeight, alignment: .leading)
            .contentShape(NewMessageSheetStyle.rowShape)
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
        .msgrTestAction(identifier, perform: action)
    }
}

/// The pushed New group screen: the existing `NewGroupSection` flow, unchanged, under a system bar with Back.
struct NewMessageGroupScreen: View {
    let model: ChatListModel?
    let onCreated: @MainActor (String) -> Void

    var body: some View {
        ScrollView {
            NewGroupSection(model: model, onCreated: onCreated)
                .padding(ChatListStyle.screenPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(NewMessageSheetStyle.background)
        .navigationTitle(NewMessageSearch.newGroup)
    }
}

/// The pushed Find by username screen: the compact sheet's flow — the `nickname.NN` field and Find over
/// `ChatListModel.openConversation(username:)`; an unknown username reads "No one has that username" beneath the field.
/// The typed name is never logged.
struct NewMessageUsernameScreen: View {
    let model: ChatListModel?
    let onOpened: @MainActor (String) -> Void

    @State private var username = ""
    @State private var isLookingUp = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: ChatListStyle.sectionSpacing) {
            SheetField(placeholder: "nickname.NN", text: $username, identifier: "new-message-username")
                .onSubmit(find)
                .onChange(of: username) { message = nil }
            if let message {
                Text(message)
                    .font(ChatListStyle.captionFont)
                    .foregroundStyle(NewMessageSheetStyle.errorInk)
                    .accessibilityIdentifier("new-message-lookup-error")
            } else {
                Text("Enter their username, with its two digits.")
                    .font(ChatListStyle.captionFont)
                    .foregroundStyle(NewMessageSheetStyle.handleInk)
            }
            Button(action: find) {
                Text("Find")
                    .font(NewMessageSheetStyle.rowFont)
                    .foregroundStyle(canFind ? ChatListStyle.accent : ChatListStyle.disabledAction)
                    .frame(maxWidth: .infinity, minHeight: NewMessageSheetStyle.minHitTarget, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .disabled(!canFind)
            .accessibilityIdentifier("new-message-find")
            Spacer(minLength: 0)
        }
        .padding(ChatListStyle.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(NewMessageSheetStyle.background)
        .navigationTitle(NewMessageSearch.findByUsername)
    }

    private var canFind: Bool {
        guard let model, model.canLookUpUsernames, !isLookingUp else { return false }
        return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func find() {
        guard canFind, let model else { return }
        let typed = username
        isLookingUp = true
        message = nil
        Task {
            let outcome = await model.openConversation(username: typed)
            isLookingUp = false
            if case let .opened(conversationID) = outcome {
                onOpened(conversationID)
            } else {
                message = outcome.message
            }
        }
    }
}
