import MsgrChatsFeature
import MsgrDesign
import SwiftUI

/// The sidebar's Folders section (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html): the "Folders" header, one row per
/// `ChatListModel.sidebarFolders` entry — All chats, each user folder in its stored order, Unread — each with its chat
/// count, and the dashed "New folder" row that opens the existing create flow (`ChatListSheet.newFolder`).
///
/// A folder row selects Chats with that filter (`ShellState.selectFolder`): the chat list column retitles itself with
/// the folder's name and lists only its chats. The selected row (the Chats destination's filter) rests on `--surface`
/// in the 600 weight and reports `.isSelected`; it uses the destination rows' press idiom (`MsgrPressStyle` with
/// `msgrPressFill`). The folder names and counts are as private as the chat list, so the section is a sensitive bar
/// (`msgrSensitiveBar`): a screenshot with Block screenshots on shows black where it is.
///
/// The section starts the chat list's observation itself (idempotent), so its counts are live on every destination, not
/// only while the chat list column is on screen. Every visual value is `SidebarStyle`'s.
struct SidebarFoldersSection: View {
    @Bindable var state: ShellState
    let chatList: ChatListModel
    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarStyle.rowGap) {
            Text(SidebarStyle.foldersTitle)
                .font(SidebarStyle.foldersHeaderFont)
                .foregroundStyle(SidebarStyle.foldersHeaderInk)
                .padding(SidebarStyle.foldersHeaderPadding)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("sidebar-folders-title")
            ForEach(chatList.sidebarFolders) { folder in
                folderRow(folder)
            }
            newFolderRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .msgrSensitiveBar()
        .task { chatList.start() }
    }

    private func folderRow(_ folder: SidebarFolder) -> some View {
        let selected = state.selection == .chats && chatList.filter == folder.filter
        let restFill: (any ShapeStyle)? = selected ? SidebarStyle.selectedRowFill : nil
        let pick = { state.selectFolder(folder.filter, in: chatList) }
        return Button(action: pick) {
            HStack(spacing: SidebarStyle.rowSpacing) {
                Image(systemName: SidebarStyle.folderSymbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: SidebarStyle.rowIconSize, height: SidebarStyle.rowIconSize)
                    .accessibilityHidden(true)
                Text(folder.title)
                    .font(SidebarStyle.rowFont(selected: selected))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(String(folder.count))
                    .font(SidebarStyle.folderCountFont)
                    .foregroundStyle(SidebarStyle.folderCountInk)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(SidebarStyle.rowInk)
            .padding(.horizontal, SidebarStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowHeight, alignment: .leading)
            .msgrPressFill(restFill, in: SidebarStyle.rowShape, traceID: folder.identifier)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(folder.title)
            .accessibilityValue(SidebarStyle.folderCountLabel(folder.count))
            .accessibilityIdentifier(folder.identifier)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .msgrTestFrame(folder.identifier)
        .msgrTestAction(folder.identifier, perform: pick)
        .msgrTestValue(folder.identifier, String(folder.count))
        .msgrTestValue("\(folder.identifier)-selected", String(selected))
    }

    private var newFolderRow: some View {
        let open = { state.chatsSheet = .newFolder }
        return Button(action: open) {
            HStack(spacing: SidebarStyle.rowSpacing) {
                Image(systemName: SidebarStyle.newFolderSymbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: SidebarStyle.newFolderIconSize, height: SidebarStyle.newFolderIconSize)
                    .accessibilityHidden(true)
                Text(SidebarStyle.newFolderTitle)
                    .font(SidebarStyle.rowFont(selected: false))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(SidebarStyle.newFolderInk)
            .padding(.horizontal, SidebarStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: SidebarStyle.rowHeight, alignment: .leading)
            .msgrPressFill(in: SidebarStyle.rowShape, traceID: "sidebar-new-folder")
            .overlay {
                SidebarStyle.rowShape.strokeBorder(
                    SidebarStyle.newFolderBorder,
                    style: StrokeStyle(
                        lineWidth: SidebarStyle.newFolderBorderWidth,
                        dash: [SidebarStyle.newFolderDash, SidebarStyle.newFolderDash]
                    )
                )
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SidebarStyle.newFolderTitle)
            .accessibilityIdentifier("sidebar-new-folder")
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .padding(.top, SidebarStyle.newFolderTop)
        .msgrTestFrame("sidebar-new-folder")
        .msgrTestAction("sidebar-new-folder", perform: open)
    }
}
