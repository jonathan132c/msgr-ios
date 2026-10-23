import MsgrCore
import MsgrDesign
import MsgrStorage
import SwiftUI

/// The Chats tab, laid out as the Main artboard (design/msgr/Main.dc.html) top to bottom: the Chats title with Camera
/// and More options buttons, the on-device search field, the folder chip row, the message-request row (only when a
/// request exists, on the unfiltered list), the conversation rows, and the floating New message button.
///
/// Every color, face and size comes from `ChatListStyle`. With a nil `model` (the app-hosted font test, previews) it
/// renders the header and an empty list without opening any database.
///
/// Its rows show decrypted previews, so it is registered as the sensitive `.chatList` screen (`msgrSensitiveScreen`,
/// MSGR-11.13-IOS): while Block screenshots is on, a screenshot or recording shows black where the list is. The
/// lifecycle (`ChatsView`'s `.task`) and the pushed conversation stay outside it.
///
/// Seams for later tickets: `onOpen` (a row tap; the conversation screen is MSGR-4.6-IOS), `onOpenRequests` (the
/// requests screen), `onEditFolders` (the chip row's Edit folders button, which pushes the Chat folders screen,
/// MSGR-4.18-IOS) and `onCamera` (no behavior is specified yet) default to no-ops.
public struct ChatListView: View {
    private let model: ChatListModel?
    private let onOpen: @MainActor (String) -> Void
    private let onOpenRequests: @MainActor () -> Void
    private let onEditFolders: @MainActor () -> Void
    private let onCamera: @MainActor () -> Void

    @State private var showsNewMessage = false
    @State private var showsNewFolder = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        model: ChatListModel?,
        onOpen: @escaping @MainActor (String) -> Void = { _ in },
        onOpenRequests: @escaping @MainActor () -> Void = {},
        onEditFolders: @escaping @MainActor () -> Void = {},
        onCamera: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.onOpen = onOpen
        self.onOpenRequests = onOpenRequests
        self.onEditFolders = onEditFolders
        self.onCamera = onCamera
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            searchField
                .padding(.top, ChatListStyle.sectionSpacing)
                .padding(.horizontal, ChatListStyle.screenPadding)
            chipRow
                .padding(.top, ChatListStyle.sectionSpacing - ChatListStyle.chipHitSlop)
                .padding(.bottom, ChatListStyle.chipRowBottomSpacing - ChatListStyle.chipHitSlop)
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomTrailing) {
            newMessageButton
                .padding(.trailing, ChatListStyle.screenPadding)
                .padding(.bottom, ChatListStyle.fabBottomInset)
        }
        .background(ChatListStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.chatList)
        .sheet(isPresented: $showsNewMessage) {
            NewMessageSheet(model: model, onOpened: onOpen)
        }
        .sheet(isPresented: $showsNewFolder) {
            NewFolderSheet(model: model)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            MsgrScreenTitle(text: "Chats", identifier: "title-chats")
            Spacer(minLength: ChatListStyle.headerButtonSpacing)
            HStack(spacing: ChatListStyle.headerButtonSpacing) {
                Button(action: onCamera) {
                    HeaderIcon(systemName: "camera")
                }
                .accessibilityLabel("Camera")
                .accessibilityIdentifier("chats-camera")
                Menu {
                    Button("New folder") { showsNewFolder = true }
                        .disabled(model == nil)
                } label: {
                    HeaderIcon(systemName: "ellipsis")
                }
                .accessibilityLabel("More options")
                .accessibilityIdentifier("chats-more-options")
            }
        }
        .frame(minHeight: ChatListStyle.headerHeight)
        .padding(.horizontal, ChatListStyle.screenPadding)
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: ChatListStyle.searchIconSpacing) {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: ChatListStyle.searchIconSize, height: ChatListStyle.searchIconSize)
                .foregroundStyle(ChatListStyle.searchPlaceholder)
                .accessibilityHidden(true)
            TextField(
                "Search on this device",
                text: searchBinding,
                prompt: Text("Search on this device").foregroundStyle(ChatListStyle.searchPlaceholder)
            )
            .font(ChatListStyle.bodyFont)
            .foregroundStyle(ChatListStyle.searchText)
            .tint(ChatListStyle.selectedChipFill)
            .autocorrectionDisabled()
            .accessibilityIdentifier("chats-search")
        }
        .padding(.horizontal, ChatListStyle.searchHorizontalPadding)
        .frame(minHeight: ChatListStyle.searchHeight)
        .background(
            ChatListStyle.searchBackground,
            in: RoundedRectangle(cornerRadius: ChatListStyle.searchCornerRadius, style: .continuous)
        )
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { model?.searchText ?? "" },
            set: { model?.searchText = $0 }
        )
    }

    // MARK: Chips

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ChatListStyle.chipSpacing) {
                FilterChip(title: "All", identifier: "chip-all", isSelected: filter == .all) {
                    model?.select(.all)
                }
                ForEach(model?.folders ?? []) { folder in
                    FilterChip(
                        title: folder.name,
                        identifier: "chip-folder-\(folder.name)",
                        isSelected: filter == .folder(folder.id)
                    ) {
                        model?.select(.folder(folder.id))
                    }
                }
                FilterChip(title: "Unread", identifier: "chip-unread", isSelected: filter == .unread) {
                    model?.select(.unread)
                }
                // MSGR-4.18-IOS: the chip row's last button opens the Chat folders screen (it was New folder; creating
                // a folder now lives there and in More options).
                Button(action: onEditFolders) {
                    Image(systemName: "pencil")
                        .resizable()
                        .scaledToFit()
                        .frame(width: ChatListStyle.smallIconSize, height: ChatListStyle.smallIconSize)
                        .foregroundStyle(ChatListStyle.editFoldersForeground)
                        .frame(width: ChatListStyle.chipHeight, height: ChatListStyle.chipHeight)
                        .overlay(
                            Circle().strokeBorder(
                                ChatListStyle.chipBorder,
                                style: StrokeStyle(
                                    lineWidth: ChatListStyle.hairline,
                                    dash: [ChatListStyle.dashLength, ChatListStyle.dashLength]
                                )
                            )
                        )
                        .frame(minWidth: ChatListStyle.minHitTarget, minHeight: ChatListStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model == nil)
                .accessibilityLabel("Edit folders")
                .accessibilityIdentifier("chip-edit-folders")
            }
            .padding(.horizontal, ChatListStyle.screenPadding)
        }
    }

    private var filter: ChatFilter {
        model?.filter ?? .all
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let model, model.showsRequestRow {
                    MessageRequestRow(count: model.requestCount, action: onOpenRequests)
                        .padding(.horizontal, ChatListStyle.requestRowInset)
                        .padding(.bottom, ChatListStyle.requestRowBottomSpacing)
                }
                ForEach(model?.rows ?? []) { row in
                    ConversationRowView(row: row, folders: model?.folders ?? []) {
                        onOpen(row.id)
                    } onAssign: { folderID in
                        try? model?.assign(row.id, to: folderID)
                    }
                }
                if model?.phase == .failed {
                    Text("Chats could not be loaded.")
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.errorText)
                        .padding(ChatListStyle.screenPadding)
                        .accessibilityIdentifier("chats-load-failed")
                }
            }
            // Clear the floating button so it never covers the last row's text.
            .padding(.bottom, ChatListStyle.fabSize + ChatListStyle.fabBottomInset)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: New message

    private var newMessageButton: some View {
        Button {
            showsNewMessage = true
        } label: {
            Image(systemName: "pencil")
                .resizable()
                .scaledToFit()
                .frame(width: ChatListStyle.fabIconSize, height: ChatListStyle.fabIconSize)
                .foregroundStyle(ChatListStyle.fabForeground)
                .frame(width: ChatListStyle.fabSize, height: ChatListStyle.fabSize)
                .background(
                    ChatListStyle.fabFill,
                    in: RoundedRectangle(cornerRadius: ChatListStyle.fabCornerRadius, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: ChatListStyle.fabCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New message")
        .accessibilityIdentifier("chats-new-message")
    }
}

/// A 44 pt header button tile (Camera, More options).
private struct HeaderIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(width: ChatListStyle.iconSize, height: ChatListStyle.iconSize)
            .foregroundStyle(ChatListStyle.headerButtonForeground)
            .frame(width: ChatListStyle.headerButtonSize, height: ChatListStyle.headerButtonSize)
            .background(
                ChatListStyle.headerButtonBackground,
                in: RoundedRectangle(cornerRadius: ChatListStyle.headerButtonCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
    }
}

/// One folder chip: 36 pt tall to the eye, 44 pt to the finger. The selected chip is filled `accent` with `onAccent`
/// text and carries the `.isSelected` trait; the others are outlined.
private struct FilterChip: View {
    let title: String
    let identifier: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(isSelected ? ChatListStyle.bodySemiBoldFont : ChatListStyle.bodyFont)
                .foregroundStyle(isSelected ? ChatListStyle.selectedChipText : ChatListStyle.chipText)
                .lineLimit(1)
                .padding(.horizontal, ChatListStyle.chipHorizontalPadding)
                .frame(minHeight: ChatListStyle.chipHeight)
                .background(isSelected ? ChatListStyle.selectedChipFill : Color.clear, in: Capsule())
                .overlay {
                    if !isSelected {
                        Capsule().strokeBorder(ChatListStyle.chipBorder, lineWidth: ChatListStyle.hairline)
                    }
                }
                .frame(minHeight: ChatListStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// "1 message request / Accept, block or report before they see anything" — above the conversation rows.
private struct MessageRequestRow: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: ChatListStyle.rowSpacing) {
                Image(systemName: "person")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.searchIconSize, height: ChatListStyle.searchIconSize)
                    .foregroundStyle(ChatListStyle.requestTitle)
                    .frame(width: ChatListStyle.requestIconSize, height: ChatListStyle.requestIconSize)
                    .background(
                        ChatListStyle.requestIconBackground,
                        in: RoundedRectangle(cornerRadius: ChatListStyle.requestIconCornerRadius, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: ChatListStyle.requestTextSpacing) {
                    Text(ChatRowPresenter.requestTitle(count: count))
                        .font(ChatListStyle.bodySemiBoldFont)
                        .foregroundStyle(ChatListStyle.requestTitle)
                    Text(ChatRowPresenter.requestSubtitle)
                        .font(ChatListStyle.captionFont)
                        .foregroundStyle(ChatListStyle.requestSubtitle)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .resizable()
                    .scaledToFit()
                    .frame(height: ChatListStyle.chevronSize)
                    .foregroundStyle(ChatListStyle.requestSubtitle)
            }
            .padding(.horizontal, ChatListStyle.requestRowPadding)
            .frame(minHeight: ChatListStyle.requestRowHeight)
            .background(
                ChatListStyle.requestBackground,
                in: RoundedRectangle(cornerRadius: ChatListStyle.requestCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(ChatRowPresenter.requestTitle(count: count)), \(ChatRowPresenter.requestSubtitle)"
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chats-message-request")
    }
}
