import MsgrDesign
import MsgrStorage
import SwiftUI

/// The Chat folders screen (MSGR-4.18-IOS), laid out as design/msgr/Folders.dc.html and pushed by the chip row's
/// Edit folders button: a 52 pt header (Back to chats and the "Chat folders" title in the display face), the intro
/// copy, one card holding the fixed All chats and Unread rows and then the user folders (each its name, its chat
/// count, a "Reorder <name>" drag handle and an "Edit <name>" pencil), and Create folder below the card.
///
/// - The fixed rows carry no action and are outside the `ForEach` the `onMove` belongs to, so they never move and
///   All chats stays first; only user folders reorder, through `ChatListModel.moveFolders`, which stores the order.
///   A reorder the store refuses shows `FolderReorderFailedRow` instead of snapping back silently (MSGR-11.50-IOS).
/// - Edit <name> and Create folder open the same name sheet as the More options menu's New folder
///   (`NewFolderSheet`).
/// - Everything here is a local write to the encrypted store; this module cannot reach the network.
/// - Every color, face and size comes from `ChatListStyle`, every string from `ChatFoldersPresenter`; every action
///   is at least 44 pt. Folder names are user data, so the screen is registered as the sensitive `.chatList` screen
///   like the list it comes from.
///
/// MSGR-4.15-IOS: each user row also carries a `warn` "Delete <name>" trash button (the fixed rows never do). It opens
/// the Delete folder sheet (`DeleteFolderSheet`); Delete folder deletes through `ChatListModel.folderStore` — the one
/// owner of delete and undo, this view holds no delete logic — and the Undo toast (`FolderUndoToast`) then sits below
/// Create folder for `FolderStore.undoWindow`.
public struct ChatFoldersView: View {
    private let model: ChatListModel
    private let onBack: @MainActor () -> Void

    @State private var sheet: NewFolderSheet.Mode?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: ChatListModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ChatListStyle.screenBackground.ignoresSafeArea())
        // Inside the sensitive container: the sheet names the folder.
        .overlay {
            if let pending = folderStore.pendingDelete {
                DeleteFolderSheet(
                    folder: pending,
                    onConfirm: { try? folderStore.confirmDelete() },
                    onCancel: { folderStore.cancelDelete() }
                )
            }
        }
        .msgrSensitiveScreen(.chatList)
        .task { model.start() }
        .onDisappear { model.dismissFolderReorderFailure() }
        .sheet(item: $sheet) { mode in
            NewFolderSheet(model: model, mode: mode)
        }
    }

    private var folderStore: FolderStore {
        model.folderStore
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: ChatListStyle.foldersHeaderGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.iconSize, height: ChatListStyle.iconSize)
                    .foregroundStyle(ChatListStyle.headerButtonForeground)
                    .frame(width: ChatListStyle.minHitTarget, height: ChatListStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(ChatFoldersPresenter.backLabel)
            .accessibilityIdentifier("folders-back")
            Text(ChatFoldersPresenter.title)
                .font(ChatListStyle.foldersTitleFont)
                .tracking(ChatListStyle.foldersTitleTracking)
                .foregroundStyle(ChatListStyle.name)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-chat-folders")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ChatListStyle.foldersHeaderInset)
        .frame(minHeight: ChatListStyle.foldersHeaderHeight)
    }

    // MARK: List

    private var list: some View {
        List {
            Text(ChatFoldersPresenter.intro)
                .font(ChatListStyle.bodyFont)
                .foregroundStyle(ChatListStyle.foldersIntro)
                .lineSpacing(ChatListStyle.foldersIntroLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("folders-intro")
                .listRowInsets(
                    EdgeInsets(
                        top: 0,
                        leading: ChatListStyle.screenPadding,
                        bottom: ChatListStyle.sectionSpacing,
                        trailing: ChatListStyle.screenPadding
                    )
                )
                .listRowBackground(ChatListStyle.foldersClear)
                .listRowSeparator(.hidden)
            FixedFolderRow(
                name: ChatFoldersPresenter.allChatsName,
                detail: ChatFoldersPresenter.allChatsDetail,
                identifier: "folders-fixed-all",
                edge: .top
            )
            FixedFolderRow(
                name: ChatFoldersPresenter.unreadName,
                detail: ChatFoldersPresenter.unreadDetail,
                identifier: "folders-fixed-unread",
                edge: model.folders.isEmpty ? .bottom : .middle
            )
            ForEach(model.folders) { folder in
                UserFolderRow(
                    folder: folder,
                    edge: folder.id == model.folders.last?.id ? .bottom : .middle,
                    onEdit: { sheet = .rename(folder) },
                    onDelete: { folderStore.requestDelete(folder) },
                    onStep: { step in model.attemptMoveFolder(id: folder.id, by: step) }
                )
            }
            .onMove { source, destination in
                model.attemptMoveFolders(fromOffsets: source, toOffset: destination)
            }
            createButton
                .listRowInsets(
                    EdgeInsets(
                        top: ChatListStyle.sectionSpacing,
                        leading: ChatListStyle.screenPadding,
                        bottom: ChatListStyle.sectionSpacing,
                        trailing: ChatListStyle.screenPadding
                    )
                )
                .listRowBackground(ChatListStyle.foldersClear)
                .listRowSeparator(.hidden)
            if model.folderReorderFailed {
                FolderReorderFailedRow()
                    .listRowInsets(
                        EdgeInsets(
                            top: 0,
                            leading: ChatListStyle.screenPadding,
                            bottom: ChatListStyle.sectionSpacing,
                            trailing: ChatListStyle.screenPadding
                        )
                    )
                    .listRowBackground(ChatListStyle.foldersClear)
                    .listRowSeparator(.hidden)
                    .moveDisabled(true)
            }
            if let toast = folderStore.toast {
                FolderUndoToast(toast: toast, onUndo: { try? folderStore.undo() })
                    .listRowInsets(
                        EdgeInsets(
                            top: 0,
                            leading: ChatListStyle.screenPadding,
                            bottom: ChatListStyle.sectionSpacing,
                            trailing: ChatListStyle.screenPadding
                        )
                    )
                    .listRowBackground(ChatListStyle.foldersClear)
                    .listRowSeparator(.hidden)
                    .moveDisabled(true)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .accessibilityIdentifier("folders-list")
    }

    private var createButton: some View {
        Button {
            sheet = .create
        } label: {
            HStack(spacing: ChatListStyle.foldersCreateGap) {
                // Decorative: VoiceOver reads only "Create folder", never the symbol's own name (MSGR-11.50-IOS).
                Image(systemName: "plus")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.foldersActionIconSize, height: ChatListStyle.foldersActionIconSize)
                    .accessibilityHidden(true)
                Text(ChatFoldersPresenter.createTitle)
                    .font(ChatListStyle.bodySemiBoldFont)
            }
            .foregroundStyle(ChatListStyle.foldersCreateText)
            .frame(maxWidth: .infinity, minHeight: ChatListStyle.foldersCreateHeight)
            .msgrPressFill(
                in: RoundedRectangle(cornerRadius: ChatListStyle.foldersCreateCornerRadius, style: .continuous),
                traceID: "folders-create"
            )
            .overlay(
                RoundedRectangle(cornerRadius: ChatListStyle.foldersCreateCornerRadius, style: .continuous)
                    .strokeBorder(
                        ChatListStyle.foldersCreateBorder,
                        style: StrokeStyle(
                            lineWidth: ChatListStyle.hairline,
                            dash: [ChatListStyle.dashLength, ChatListStyle.dashLength]
                        )
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier("folders-create")
    }
}

/// Where a row sits in the folders card: only the card's first and last rows are rounded.
enum FolderCardEdge: Equatable {
    case top
    case middle
    case bottom
}

/// A card row's background: `surface`, rounded only at the card's ends, with the artboard's 1 px bottom border in the
/// screen background between rows; inset like the screen's content.
private struct FolderCardRowBackground: View {
    let edge: FolderCardEdge

    var body: some View {
        let radius = ChatListStyle.foldersCardCornerRadius
        UnevenRoundedRectangle(
            topLeadingRadius: edge == .top ? radius : 0,
            bottomLeadingRadius: edge == .bottom ? radius : 0,
            bottomTrailingRadius: edge == .bottom ? radius : 0,
            topTrailingRadius: edge == .top ? radius : 0,
            style: .continuous
        )
        .fill(ChatListStyle.foldersCard)
        .overlay(alignment: .bottom) {
            if edge != .bottom {
                Rectangle()
                    .fill(ChatListStyle.foldersRowSeparator)
                    .frame(height: ChatListStyle.hairline)
            }
        }
        .padding(.horizontal, ChatListStyle.screenPadding)
    }
}

/// A row's name over its detail line, read as one element ("Work, 6 chats"). One line each at the standard text
/// sizes; at the accessibility sizes the lines wrap instead of truncating, so a long name stays readable
/// (MSGR-11.50-IOS).
struct FolderRowText: View {
    let name: String
    let detail: String
    let identifier: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The line cap for `size`: nil (wrap) at the accessibility sizes, 1 otherwise.
    static func lineLimit(for size: DynamicTypeSize) -> Int? {
        size.isAccessibilitySize ? nil : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ChatListStyle.foldersRowTextGap) {
            Text(name)
                .font(ChatListStyle.bodySemiBoldFont)
                .foregroundStyle(ChatListStyle.foldersRowName)
            Text(detail)
                .font(ChatListStyle.captionFont)
                .foregroundStyle(ChatListStyle.foldersRowDetail)
        }
        .lineLimit(Self.lineLimit(for: dynamicTypeSize))
        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ChatFoldersPresenter.rowLabel(name: name, detail: detail))
        .accessibilityIdentifier(identifier)
    }
}

/// All chats or Unread: text only, no action.
private struct FixedFolderRow: View {
    let name: String
    let detail: String
    let identifier: String
    let edge: FolderCardEdge

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        FolderRowText(name: name, detail: detail, identifier: identifier)
            .frame(minHeight: ChatListStyle.foldersRowHeight)
            .listRowInsets(
                EdgeInsets(
                    top: 0,
                    leading: ChatListStyle.screenPadding + ChatListStyle.foldersFixedRowLeading,
                    bottom: 0,
                    trailing: ChatListStyle.screenPadding + ChatListStyle.foldersFixedRowTrailing
                )
            )
            .listRowBackground(FolderCardRowBackground(edge: edge))
            .listRowSeparator(.hidden)
            .moveDisabled(true)
    }
}

/// One user folder: the drag handle, its name and count, Edit and Delete (MSGR-4.15-IOS, the `warn` trash). The
/// handle is not a control of its own — a long press on the row starts the List's drag (`onMove`) — so for VoiceOver
/// it offers Move up and Move down.
private struct UserFolderRow: View {
    let folder: ChatFolder
    let edge: FolderCardEdge
    let onEdit: @MainActor () -> Void
    let onDelete: @MainActor () -> Void
    let onStep: @MainActor (Int) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: ChatListStyle.foldersRowGap) {
            Image(systemName: "circle.grid.2x3.fill")
                .resizable()
                .scaledToFit()
                .frame(width: ChatListStyle.foldersActionIconSize, height: ChatListStyle.foldersActionIconSize)
                .foregroundStyle(ChatListStyle.foldersHandle)
                .frame(width: ChatListStyle.minHitTarget, height: ChatListStyle.minHitTarget)
                .contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel(ChatFoldersPresenter.reorderLabel(folder))
                // No `.isButton` (MSGR-11.50-IOS): the handle has no default action, so announcing a button would
                // promise a double-tap that does nothing; VoiceOver reorders through the two named actions below.
                .accessibilityIdentifier("folders-reorder-\(folder.name)")
                .accessibilityAction(named: "Move up") { onStep(-1) }
                .accessibilityAction(named: "Move down") { onStep(1) }
            FolderRowText(
                name: folder.name,
                detail: ChatFoldersPresenter.countText(folder.chatCount),
                identifier: "folders-row-\(folder.name)"
            )
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.foldersActionIconSize, height: ChatListStyle.foldersActionIconSize)
                    .foregroundStyle(ChatListStyle.foldersEdit)
                    .frame(width: ChatListStyle.minHitTarget, height: ChatListStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(ChatFoldersPresenter.editLabel(folder))
            .accessibilityIdentifier("folders-edit-\(folder.name)")
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.foldersActionIconSize, height: ChatListStyle.foldersActionIconSize)
                    .foregroundStyle(ChatListStyle.foldersDelete)
                    .frame(width: ChatListStyle.minHitTarget, height: ChatListStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(ChatFoldersPresenter.deleteLabel(folder))
            .accessibilityIdentifier("folders-delete-\(folder.name)")
        }
        .frame(minHeight: ChatListStyle.foldersRowHeight)
        .listRowInsets(
            EdgeInsets(
                top: 0,
                leading: ChatListStyle.screenPadding + ChatListStyle.foldersRowLeading,
                bottom: 0,
                trailing: ChatListStyle.screenPadding + ChatListStyle.foldersRowTrailing
            )
        )
        .listRowBackground(FolderCardRowBackground(edge: edge))
        .listRowSeparator(.hidden)
    }
}
