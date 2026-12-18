import MsgrDesign
import SwiftUI

/// Where the form sheet's own navigation stack can push (the sheet's root draws the artboard's custom header, so the
/// system bar is hidden there and shown only on these screens).
enum NewMessageRoute: Hashable {
    case newGroup
    case findByUsername
    case findContacts
}

private extension View {
    /// The sheet's root draws its own header, so the system bar is hidden there (iOS only: macOS has none).
    func hidingNavigationBar() -> some View {
        #if os(iOS)
            toolbar(.hidden, for: .navigationBar)
        #else
            self
        #endif
    }
}

/// The regular-width New message form sheet (MSGR-32.6-IOS, design/msgr/iPadNewMessage.dc.html): a 540 × 660 pt
/// dialog over the split view, titled "New message", with a Cancel button (Escape dismisses it, `.cancelAction`), the
/// "Name, username or number" search over the accepted, unblocked direct chats (`NewMessageSearch` owns the filter and
/// the copy), the three action rows while nothing is typed, and the contact rows. Picking a contact dismisses the
/// sheet and hands its conversation id to `onOpened`, which the shell turns into "that chat is selected and open in
/// the conversation column". Return in the search field with no match looks the typed name up as an exact username
/// (`ChatListModel.openConversation(username:)`, the same path as the compact sheet). New group, Find by username and
/// Find by phone number push the existing flows. Every value comes from `NewMessageSheetStyle`; the compact screen's
/// `NewMessageSheet` is untouched.
///
/// Escape belongs to the root's Cancel, so it dismisses the sheet from the root screen only.
struct NewMessageFormSheet: View {
    let model: ChatListModel?
    let onOpened: @MainActor (String) -> Void

    @State private var query = ""
    @State private var contacts: [NewMessageContact] = []
    @State private var path: [NewMessageRoute] = []
    @State private var findContacts: FindContactsModel?
    @State private var isLookingUp = false
    @State private var lookupMessage: String?
    @Environment(\.dismiss) private var dismiss

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var search: NewMessageSearch {
        NewMessageSearch(contacts: contacts, query: query)
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                header
                searchField
                pane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(NewMessageSheetStyle.background)
            .hidingNavigationBar()
            .navigationDestination(for: NewMessageRoute.self) { route in
                destination(route)
            }
        }
        .tint(ChatListStyle.accent)
        .frame(width: NewMessageSheetStyle.width, height: NewMessageSheetStyle.height)
        .background(NewMessageSheetStyle.background)
        .clipShape(NewMessageSheetStyle.shape)
        .overlay(
            NewMessageSheetStyle.shape
                .strokeBorder(NewMessageSheetStyle.border, lineWidth: NewMessageSheetStyle.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("new-message-sheet")
        .task { await model?.observeNewMessageContacts { contacts = $0 } }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Text(NewMessageSearch.cancel)
                    .font(NewMessageSheetStyle.bodyFont)
                    .foregroundStyle(NewMessageSheetStyle.titleInk)
                    .padding(.horizontal, NewMessageSheetStyle.cancelPadding)
                    .frame(minHeight: NewMessageSheetStyle.minHitTarget)
                    .contentShape(NewMessageSheetStyle.cancelShape)
            }
            .buttonStyle(MsgrPressStyle())
            .keyboardShortcut(.cancelAction)
            .frame(width: NewMessageSheetStyle.headerSideColumn, alignment: .leading)
            .accessibilityIdentifier("new-message-cancel")
            Text(NewMessageSearch.title)
                .font(NewMessageSheetStyle.titleFont)
                .foregroundStyle(NewMessageSheetStyle.titleInk)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("new-message-title")
            Color.clear.frame(width: NewMessageSheetStyle.headerSideColumn)
        }
        .padding(.horizontal, NewMessageSheetStyle.headerPadding)
        .frame(height: NewMessageSheetStyle.headerHeight)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NewMessageSheetStyle.headerBorder)
                .frame(height: NewMessageSheetStyle.headerBorderWidth)
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: NewMessageSheetStyle.searchGap) {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: NewMessageSheetStyle.searchIconSize, height: NewMessageSheetStyle.searchIconSize)
                .foregroundStyle(NewMessageSheetStyle.searchPlaceholder)
                .accessibilityHidden(true)
            TextField(
                NewMessageSearch.searchPlaceholder,
                text: $query,
                prompt: Text(NewMessageSearch.searchPlaceholder).foregroundStyle(NewMessageSheetStyle.searchPlaceholder)
            )
            .font(NewMessageSheetStyle.bodyFont)
            .foregroundStyle(NewMessageSheetStyle.searchText)
            .tint(ChatListStyle.accent)
            .autocorrectionDisabled()
            .onSubmit(lookUpTypedUsername)
            .onChange(of: query) { lookupMessage = nil }
            .accessibilityIdentifier("new-message-search")
        }
        .padding(.horizontal, NewMessageSheetStyle.searchInnerPadding)
        .frame(minHeight: NewMessageSheetStyle.searchHeight)
        .background(NewMessageSheetStyle.searchFill, in: NewMessageSheetStyle.searchShape)
        .padding(NewMessageSheetStyle.searchPadding)
    }

    // MARK: Pane

    private var pane: some View {
        let search = search
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if search.showsActions {
                    actionRows
                }
                Text(search.sectionTitle)
                    .font(NewMessageSheetStyle.sectionFont)
                    .foregroundStyle(NewMessageSheetStyle.sectionInk)
                    .padding(NewMessageSheetStyle.sectionInsets)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("new-message-section")
                    .msgrTestValue("new-message-section", search.sectionTitle)
                ForEach(search.contacts) { contact in
                    NewMessageContactRow(contact: contact) { opened(contact.id) }
                }
                if model?.newMessageContactsFailed == true {
                    note("Couldn’t load your contacts.", identifier: "new-message-contacts-failed", isError: true)
                } else if let empty = search.emptyText {
                    note(empty, identifier: "new-message-empty", isError: false)
                }
                if let lookupMessage {
                    note(lookupMessage, identifier: "new-message-lookup-error", isError: true)
                }
            }
            .padding(NewMessageSheetStyle.paneInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder
    private var actionRows: some View {
        if model?.canCreateGroups == true {
            NewMessageActionRow(
                title: NewMessageSearch.newGroup, symbol: "person.2", identifier: "new-message-new-group"
            ) {
                path.append(.newGroup)
            }
        }
        if model?.canLookUpUsernames == true {
            NewMessageActionRow(
                title: NewMessageSearch.findByUsername, symbol: "at", identifier: "new-message-find-username"
            ) {
                path.append(.findByUsername)
            }
        }
        if model?.canFindContacts == true {
            NewMessageActionRow(
                title: NewMessageSearch.findByPhone, symbol: "number", identifier: "new-message-find-phone"
            ) {
                findContacts = model?.makeFindContacts()
                if findContacts != nil {
                    path.append(.findContacts)
                }
            }
        }
    }

    private func note(_ text: String, identifier: String, isError: Bool) -> some View {
        Text(text)
            .font(NewMessageSheetStyle.emptyFont)
            .foregroundStyle(isError ? NewMessageSheetStyle.errorInk : NewMessageSheetStyle.emptyInk)
            .lineSpacing(NewMessageSheetStyle.emptyLineSpacing)
            .padding(NewMessageSheetStyle.emptyInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(identifier)
            .msgrTestValue(identifier, text)
    }

    // MARK: Destinations and actions

    @ViewBuilder
    private func destination(_ route: NewMessageRoute) -> some View {
        switch route {
        case .newGroup:
            NewMessageGroupScreen(model: model, onCreated: opened)
        case .findByUsername:
            NewMessageUsernameScreen(model: model, onOpened: opened)
        case .findContacts:
            if let findContacts {
                FindContactsView(model: findContacts, onOpened: opened)
            }
        }
    }

    private func opened(_ conversationID: String) {
        dismiss()
        onOpened(conversationID)
    }

    /// Return with a query and no contact it matches: look the typed name up as an exact username, opening (creating
    /// when needed) its conversation, else say why beneath the list. The typed name is never logged.
    private func lookUpTypedUsername() {
        guard let model, model.canLookUpUsernames, !isLookingUp, search.contacts.isEmpty,
              let name = search.lookupName else { return }
        isLookingUp = true
        lookupMessage = nil
        Task {
            let outcome = await model.openConversation(username: name)
            isLookingUp = false
            if case let .opened(conversationID) = outcome {
                opened(conversationID)
            } else {
                lookupMessage = outcome.message
            }
        }
    }
}
