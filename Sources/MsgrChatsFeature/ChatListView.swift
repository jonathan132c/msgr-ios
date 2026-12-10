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
/// MSGR-4.18-IOS) and `onCamera` (the header's Camera button; the shell opens the camera sheet, MSGR-31.2-IOS) default
/// to no-ops.
///
/// MSGR-4.16-IOS (design/msgr/FolderMenu.dc.html): holding a USER folder chip for 0.5 s — or VoiceOver's
/// "Folder options" action on it — opens `FolderChipMenu` below it. All and Unread have no options menu.
/// Chips use the shared press fill. The menu opens with an impact haptic and consumes the selecting tap.
/// Edit folder and Reorder folders call `onEditFolders`; Delete
/// folder raises the same `DeleteFolderSheet` through `FolderStore`, whose confirmation deletes with the toast
/// `Deleted "<name>". Chats kept in All.` shown here with Undo for the store's undo window.
public struct ChatListView: View {
    // `model`, `onEditFolders` and the menu state are internal for the chip menu extension (ChatListView+FolderMenu).
    let model: ChatListModel?
    private let onOpen: @MainActor (String) -> Void
    private let onOpenRequests: @MainActor () -> Void
    let onEditFolders: @MainActor () -> Void
    private let onCamera: @MainActor () -> Void
    private let onPhotos: (@MainActor () -> Void)?

    @State private var showsNewMessage = false
    @State private var showsNewFolder = false
    @State private var removing: ChatRemovalRequest?
    @State private var removalFailed = false
    @State private var removalInProgress = false
    /// The user folder whose options menu is open (MSGR-4.16-IOS), or nil.
    @State var menuFolderID: String?
    /// Whether the pending delete was raised from the chip menu, so only that one shows its sheet here.
    @State var deletingFromMenu = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        model: ChatListModel?,
        onOpen: @escaping @MainActor (String) -> Void = { _ in },
        onOpenRequests: @escaping @MainActor () -> Void = {},
        onEditFolders: @escaping @MainActor () -> Void = {},
        onCamera: @escaping @MainActor () -> Void = {},
        onPhotos: (@MainActor () -> Void)? = nil
    ) {
        self.model = model
        self.onOpen = onOpen
        self.onOpenRequests = onOpenRequests
        self.onEditFolders = onEditFolders
        self.onCamera = onCamera
        self.onPhotos = onPhotos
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
        // MSGR-4.16-IOS, inside the sensitive container (they name folders): the toast, the menu, the sheet.
        .overlay(alignment: .bottom) { undoToast }
        .overlayPreferenceValue(FolderChipAnchors.self) { anchors in folderMenu(anchors) }
        .overlay { deleteSheet }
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
        .sensoryFeedback(.impact, trigger: menuFolderID) { _, opened in opened != nil }
        .onChange(of: model?.folders) { _, folders in
            if let id = menuFolderID, folders?.contains(where: { $0.id == id }) != true {
                menuFolderID = nil
            }
        }
        // The menu lives inside the Chats tab and TabView keeps this view's state across tab switches: close it when
        // the tab's content goes away, so it is never still open (with its scrim) on return.
        .onDisappear { menuFolderID = nil }
        .onChange(of: model?.folderStore.pendingDelete == nil) { _, closed in
            if closed {
                deletingFromMenu = false
            }
        }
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
                CameraSourceButton(onCamera: onCamera, onPhotos: onPhotos) {
                    HeaderIcon(systemName: "camera")
                }
                .accessibilityLabel("Camera")
                .accessibilityIdentifier("chats-camera")
                MsgrPressMenu(paintsLabel: false) {
                    Button("New folder") { showsNewFolder = true }
                        .accessibilityIdentifier("msgr-menu-new-folder")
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
            .tint(ChatListStyle.accent)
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
                        isSelected: filter == .folder(folder.id),
                        options: FilterChip.Options(folderID: folder.id, isOpen: menuFolderID == folder.id) {
                            openMenu(folder)
                        }
                    ) {
                        // The release of the press that opened the menu lands here too: it must not select.
                        guard menuFolderID == nil else { return }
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
                        .msgrPressFill(in: Circle(), traceID: "chip-edit-folders")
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
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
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
                .msgrPressFill(
                    ChatListStyle.fabFill,
                    in: RoundedRectangle(cornerRadius: ChatListStyle.fabCornerRadius, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: ChatListStyle.fabCornerRadius, style: .continuous))
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel("New message")
        .accessibilityIdentifier("chats-new-message")
    }
}

/// A 44 pt header button tile (Camera, More options) on the neutral fade (MSGR-27.12-IOS; the render tests draw it).
struct HeaderIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(width: ChatListStyle.iconSize, height: ChatListStyle.iconSize)
            .foregroundStyle(ChatListStyle.headerButtonForeground)
            .frame(width: ChatListStyle.headerButtonSize, height: ChatListStyle.headerButtonSize)
            .msgrPressFill(
                ChatListStyle.headerButtonBackground,
                in: RoundedRectangle(cornerRadius: ChatListStyle.headerButtonCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
    }
}

extension ChatListView {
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
                    let removalAvailable = !removalInProgress && model?.removal != nil
                    let canDelete = removalAvailable && !row.isGroup && !row.isNoteToSelf
                    ConversationRowView(
                        row: row, folders: model?.folders ?? [], onOpen: { onOpen(row.id) },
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
            .msgrPressFill(
                ChatListStyle.requestBackground,
                in: RoundedRectangle(cornerRadius: ChatListStyle.requestCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(ChatRowPresenter.requestTitle(count: count)), \(ChatRowPresenter.requestSubtitle)"
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chats-message-request")
    }
}
