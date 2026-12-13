import MsgrDesign
import SwiftUI

/// The iPad chat list column (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html, the "Chats split view" artboard's chat
/// list `section`), top to bottom: a 56 pt header holding the `leading` slot (the shell's Hide / Show sidebar button),
/// the title and the 44 pt New message button; the "Search on this device" field; then the list pane with the
/// message-request banner (only when a request exists, on the unfiltered list) above today's conversation rows. The
/// open conversation's row rests on `--surface` and reports `.isSelected`.
///
/// The title is the selected folder's own name (`ChatListModel.columnTitle`: "All chats" by default, "Work", "Unread"),
/// 28 pt Bricolage Grotesque bold, one line, truncating at the tail, identifier `title-chats` (the compact title's own,
/// which the iPad UI pass already finds). Every value comes from `ChatListColumnStyle`. MSGR-32.3-IOS: the New message
/// button's tooltip reads "New message (⌘N)", the search field ends in the artboard's ⌘F chip, and each bump of
/// `searchFocusRequest` (the shell's ⌘F) focuses the field. ⌘N itself is registered once, by the shell's
/// `SplitChatsKeyboardShortcuts`, which sets the same New message sheet a tap opens (MSGR-32.6-IOS's form sheet).
///
/// Its rows show decrypted previews, so the whole column is the sensitive `.chatList` screen, as `ChatListView` is.
/// The compact `ChatListView` is untouched: this is the regular-width sibling over the SAME `ChatListModel`, rows and
/// seams (`onOpen`, `onOpenRequests`, and `onNewMessage`, which the shell turns into the New message sheet).
///
/// DEBUG: the title, the row ids, each row and the banner record themselves with `MsgrTestProbe`, which the hosted
/// split-view tests read; Release compiles none of it.
public struct ChatListColumnView<Leading: View>: View {
    private let model: ChatListModel?
    private let selectedConversationID: String?
    private let onOpen: @MainActor (String) -> Void
    private let onOpenRequests: @MainActor () -> Void
    private let onNewMessage: @MainActor () -> Void
    private let leading: Leading
    /// The shell's ⌘F counter: every change focuses the search field (MSGR-32.3-IOS).
    private let searchFocusRequest: Int

    @FocusState private var searchFocused: Bool

    /// The row menu's Delete for me / Disband, confirmed and performed exactly as `ChatListView` does.
    @State private var removing: ChatRemovalRequest?
    @State private var removalFailed = false
    @State private var removalInProgress = false

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `selectedConversationID` is the open conversation (its row is selected); nil selects none.
    /// `searchFocusRequest` is a counter, not a flag: each change focuses the search field.
    public init(
        model: ChatListModel?,
        selectedConversationID: String?,
        onOpen: @escaping @MainActor (String) -> Void,
        onOpenRequests: @escaping @MainActor () -> Void,
        onNewMessage: @escaping @MainActor () -> Void,
        searchFocusRequest: Int = 0,
        @ViewBuilder leading: () -> Leading
    ) {
        self.model = model
        self.selectedConversationID = selectedConversationID
        self.onOpen = onOpen
        self.onOpenRequests = onOpenRequests
        self.onNewMessage = onNewMessage
        self.searchFocusRequest = searchFocusRequest
        self.leading = leading()
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            searchField
                .padding(ChatListColumnStyle.searchPadding)
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ChatListColumnStyle.background.ignoresSafeArea())
        .alert(
            removing?.title ?? "", isPresented: Binding(
                get: { removing != nil },
                set: {
                    if !$0 {
                        removing = nil
                    }
                }
            ), presenting: removing
        ) { request in
            Button("Cancel", role: .cancel) {}
            Button(request.action, role: .destructive) { remove(request) }
        } message: { request in
            Text(request.message)
        }
        .alert("Couldn’t remove the conversation", isPresented: $removalFailed) {
            Button("OK", role: .cancel) {}
        }
        .msgrSensitiveScreen(.chatList)
    }

    // MARK: Header

    private var title: String {
        model?.columnTitle ?? "All chats"
    }

    private var header: some View {
        HStack(spacing: ChatListColumnStyle.headerGap) {
            leading
            Text(title)
                .font(ChatListColumnStyle.titleFont)
                .tracking(ChatListColumnStyle.titleTracking)
                .foregroundStyle(ChatListColumnStyle.titleInk)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-chats")
                .msgrTestValue("chat-list-title", title)
            newMessageButton
        }
        .padding(ChatListColumnStyle.headerPadding)
        .frame(height: ChatListColumnStyle.headerHeight)
    }

    private var newMessageButton: some View {
        Button(action: onNewMessage) {
            Image(systemName: ChatListColumnStyle.newMessageSymbol)
                .resizable()
                .scaledToFit()
                .frame(
                    width: ChatListColumnStyle.newMessageIconSize, height: ChatListColumnStyle.newMessageIconSize
                )
                .foregroundStyle(ChatListColumnStyle.newMessageInk)
                .frame(width: ChatListColumnStyle.newMessageSize, height: ChatListColumnStyle.newMessageSize)
                .msgrPressFill(
                    ChatListColumnStyle.newMessageFill,
                    in: ChatListColumnStyle.newMessageShape,
                    traceID: "chats-new-message"
                )
                .contentShape(ChatListColumnStyle.newMessageShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(ChatListColumnStyle.newMessageLabel)
        .accessibilityIdentifier("chats-new-message")
        .msgrTooltip(ChatListColumnStyle.newMessageTooltip, id: "chats-new-message")
        .msgrTestAction("chats-new-message", perform: onNewMessage)
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: ChatListColumnStyle.searchGap) {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: ChatListColumnStyle.searchIconSize, height: ChatListColumnStyle.searchIconSize)
                .foregroundStyle(ChatListColumnStyle.searchPlaceholder)
                .accessibilityHidden(true)
            TextField(
                ChatListColumnStyle.searchPrompt,
                text: searchBinding,
                prompt: Text(ChatListColumnStyle.searchPrompt).foregroundStyle(ChatListColumnStyle.searchPlaceholder)
            )
            .font(ChatListStyle.bodyFont)
            .foregroundStyle(ChatListColumnStyle.searchText)
            .tint(ChatListStyle.accent)
            .autocorrectionDisabled()
            .focused($searchFocused)
            .accessibilityIdentifier("chats-search")
            .msgrTestValue("chats-search-focused", searchFocused ? "true" : "false")
            ChatListSearchHint()
        }
        .padding(.horizontal, ChatListColumnStyle.searchInnerPadding)
        .frame(minHeight: ChatListColumnStyle.searchHeight)
        .background(ChatListColumnStyle.searchFill, in: ChatListColumnStyle.searchShape)
        .onChange(of: searchFocusRequest) { searchFocused = true }
        .msgrTestFrame("chats-search-field")
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { model?.searchText ?? "" },
            set: { model?.searchText = $0 }
        )
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: ChatListColumnStyle.rowGap) {
                if let model, model.showsRequestRow {
                    requestBanner(count: model.requestCount)
                }
                ForEach(model?.rows ?? []) { row in
                    let removalAvailable = !removalInProgress && model?.removal != nil
                    let canDelete = removalAvailable && !row.isGroup && !row.isNoteToSelf
                    ConversationRowView(
                        row: row, folders: model?.folders ?? [], selection: row.id == selectedConversationID,
                        onOpen: { onOpen(row.id) },
                        onAssign: { try? model?.assign(row.id, to: $0) },
                        onDelete: canDelete ? {
                            removing = ChatRemovalRequest(row: row, disband: false)
                        } : nil,
                        disband: removalAvailable ? {
                            removing = ChatRemovalRequest(row: row, disband: true)
                        } : nil,
                        canDisband: {
                            !row.isNoteToSelf && (!row.isGroup || model?.removal?.canDisbandGroup(row.id) == true)
                        }
                    )
                    .msgrTestFrame("chat-row-\(row.id)")
                    .msgrTestValue("chat-row-\(row.id)", row.preview)
                    .msgrTestAction("chat-row-\(row.id)") { onOpen(row.id) }
                }
                if model?.phase == .failed {
                    Text("Chats could not be loaded.")
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.errorText)
                        .padding(ChatListStyle.screenPadding)
                        .accessibilityIdentifier("chats-load-failed")
                }
            }
            .padding(ChatListColumnStyle.listPadding)
            .msgrTestValue("chat-list-rows", (model?.rows ?? []).map(\.id).joined(separator: ","))
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func remove(_ request: ChatRemovalRequest) {
        guard !removalInProgress, let service = model?.removal else { return }
        removalInProgress = true
        Task {
            defer { removalInProgress = false }
            do {
                try await service.perform(request.row.id, request.disband, request.row.isGroup)
            } catch {
                removalFailed = true
            }
        }
    }

    /// "1 message request / Accept, block or report first" on the neutral fade, above the rows (the artboard's banner).
    private func requestBanner(count: Int) -> some View {
        let title = ChatRowPresenter.requestTitle(count: count)
        let subtitle = ChatRowPresenter.requestBannerSubtitle
        return Button(action: onOpenRequests) {
            HStack(spacing: ChatListColumnStyle.requestGap) {
                Image(systemName: "person")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListColumnStyle.requestIconSize, height: ChatListColumnStyle.requestIconSize)
                    .foregroundStyle(ChatListColumnStyle.requestTitleInk)
                    .frame(width: ChatListColumnStyle.requestTile, height: ChatListColumnStyle.requestTile)
                    .background(ChatListColumnStyle.requestTileFill, in: ChatListColumnStyle.requestTileShape)
                VStack(alignment: .leading, spacing: ChatListColumnStyle.requestTextGap) {
                    Text(title)
                        .font(ChatListStyle.bodySemiBoldFont)
                        .foregroundStyle(ChatListColumnStyle.requestTitleInk)
                    Text(subtitle)
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListColumnStyle.requestSubtitleInk)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .resizable()
                    .scaledToFit()
                    .frame(height: ChatListColumnStyle.requestChevronSize)
                    .foregroundStyle(ChatListColumnStyle.requestSubtitleInk)
            }
            .padding(.horizontal, ChatListColumnStyle.requestPadding)
            .frame(minHeight: ChatListColumnStyle.requestHeight)
            .msgrPressFill(
                ChatListColumnStyle.requestFill, in: ChatListColumnStyle.requestShape,
                traceID: "chats-message-request"
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .padding(.bottom, ChatListColumnStyle.requestBottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chats-message-request")
        .msgrTestFrame("chats-message-request")
        .msgrTestAction("chats-message-request", perform: onOpenRequests)
        .msgrTestValue("chats-message-request", "\(title), \(subtitle)")
    }
}

/// The artboard's ⌘F chip (MSGR-32.3-IOS): mono 12 pt in a 1 pt `--line` outline. It is decorative — the shortcut is
/// listed in the system's ⌘ overlay — so VoiceOver skips it rather than stopping on a lone "⌘F" glyph; with VoiceOver
/// off (the UI tests) it keeps its identifier.
private struct ChatListSearchHint: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        Text(ChatListColumnStyle.searchHintText)
            .font(ChatListColumnStyle.searchHintFont)
            .foregroundStyle(ChatListColumnStyle.searchHintInk)
            .lineLimit(1)
            .fixedSize()
            .padding(ChatListColumnStyle.searchHintPadding)
            .overlay {
                ChatListColumnStyle.searchHintShape.strokeBorder(
                    ChatListColumnStyle.searchHintBorder, lineWidth: ChatListColumnStyle.searchHintBorderWidth
                )
            }
            .accessibilityHidden(voiceOverEnabled)
            .accessibilityIdentifier("chats-search-hint")
            .msgrTestFrame("chats-search-hint")
    }
}
