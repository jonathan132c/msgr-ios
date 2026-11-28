import MsgrDesign
import MsgrStorage
import SwiftUI

/// A user folder chip's options menu (MSGR-4.16-IOS), laid out as design/msgr/FolderMenu.dc.html: the screen dimmed
/// by `menuScrim`, the held chip redrawn above the dim with its highlight ring, and a 232 pt `surface2` card 6 pt
/// below the chip holding a header (the folder's name and "N chats"), Edit folder, Reorder folders and the
/// destructive Delete folder.
///
/// - The card starts at the chip's leading edge and is moved back inside `screenPadding` when that would put it past
///   either edge (the artboard clamps Family's menu the same way).
/// - A tap on the scrim, or VoiceOver's escape gesture, only calls `onClose`. The scrim is the artboard's
///   "Close folder options" button. The overlay is modal within the Chats tab's content only: it is drawn inside
///   the tab, so the system tab bar stays live outside it, and `ChatListView` closes the menu when the tab's
///   content disappears (a tab switch), so it is never still open on return.
/// - At accessibility text sizes the header and row labels wrap (`labelLineLimit`) instead of truncating in the
///   fixed-width card.
/// - It only calls back: `ChatListView` routes Edit / Reorder to the Chat folders screen and Delete folder to
///   `FolderStore` (the one owner of delete and undo).
struct FolderChipMenu: View {
    let folder: ChatFolder
    /// The chip's capsule, in this view's coordinate space.
    let chipFrame: CGRect
    let containerSize: CGSize
    let isSelected: Bool
    let onEdit: @MainActor () -> Void
    let onReorder: @MainActor () -> Void
    let onDelete: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The menu's label line limit: one line normally, unlimited at accessibility sizes, so the 232 pt card wraps
    /// "Reorder folders" or a long folder name instead of cutting it off.
    static func labelLineLimit(for size: DynamicTypeSize) -> Int? {
        size.isAccessibilitySize ? nil : 1
    }

    /// Where the card's leading edge goes: under the chip, kept `edgeInset` inside a `width`-wide container.
    static func cardMinX(chipMinX: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let inset = ChatListStyle.folderMenuEdgeInset
        let maxX = max(inset, containerWidth - ChatListStyle.folderMenuWidth - inset)
        return min(max(chipMinX, inset), maxX)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            scrim
            FolderChipLabel(title: folder.name, isSelected: isSelected, isRinged: true)
                .offset(x: chipFrame.minX, y: chipFrame.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            card
                .offset(
                    x: Self.cardMinX(chipMinX: chipFrame.minX, containerWidth: containerSize.width),
                    y: chipFrame.maxY + ChatListStyle.folderMenuChipGap
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { onClose() }
    }

    private var scrim: some View {
        ChatListStyle.folderMenuScrim
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { onClose() }
            .accessibilityElement()
            .accessibilityLabel(ChatFoldersPresenter.menuClose)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onClose() }
            .accessibilityIdentifier("folder-menu-scrim")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: ChatListStyle.folderMenuHeaderGap) {
                Text(folder.name)
                    .font(ChatListStyle.bodySemiBoldFont)
                    .foregroundStyle(ChatListStyle.folderMenuTitle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("folder-menu-title")
                Text(ChatFoldersPresenter.countText(folder.chatCount))
                    .font(ChatListStyle.captionFont)
                    .foregroundStyle(ChatListStyle.folderMenuMeta)
                    .accessibilityIdentifier("folder-menu-count")
            }
            .lineLimit(Self.labelLineLimit(for: dynamicTypeSize))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, ChatListStyle.folderMenuHeaderTop)
            .padding(.bottom, ChatListStyle.folderMenuHeaderBottom)
            .padding(.horizontal, ChatListStyle.folderMenuHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            separator
            FolderMenuItem(
                systemImage: "pencil",
                title: ChatFoldersPresenter.menuEdit,
                color: ChatListStyle.folderMenuItemText,
                font: ChatListStyle.bodyFont,
                identifier: "folder-menu-edit",
                action: onEdit
            )
            FolderMenuItem(
                systemImage: "list.bullet",
                title: ChatFoldersPresenter.menuReorder,
                color: ChatListStyle.folderMenuItemText,
                font: ChatListStyle.bodyFont,
                identifier: "folder-menu-reorder",
                action: onReorder
            )
            separator
            FolderMenuItem(
                systemImage: "trash",
                title: ChatFoldersPresenter.menuDelete,
                color: ChatListStyle.folderMenuDelete,
                font: ChatListStyle.bodySemiBoldFont,
                identifier: "folder-menu-delete",
                action: onDelete
            )
        }
        .frame(width: ChatListStyle.folderMenuWidth)
        .background(
            ChatListStyle.folderMenuBackground,
            in: RoundedRectangle(cornerRadius: ChatListStyle.folderMenuCornerRadius, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: ChatListStyle.folderMenuCornerRadius, style: .continuous))
        .shadow(
            color: ChatListStyle.folderMenuShadow,
            radius: ChatListStyle.folderMenuShadowRadius,
            y: ChatListStyle.folderMenuShadowY
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ChatFoldersPresenter.menuLabel(folder.name))
        .accessibilityIdentifier("folder-menu")
    }

    private var separator: some View {
        Rectangle()
            .fill(ChatListStyle.folderMenuSeparator)
            .frame(height: ChatListStyle.hairline)
            .accessibilityHidden(true)
    }
}

/// One 48 pt menu row: an 18 pt glyph 12 pt before its label, the whole row tappable.
private struct FolderMenuItem: View {
    let systemImage: String
    let title: String
    let color: Color
    let font: Font
    let identifier: String
    let action: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: ChatListStyle.folderMenuItemGap) {
                Image(systemName: systemImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: ChatListStyle.folderMenuIconSize, height: ChatListStyle.folderMenuIconSize)
                    .accessibilityHidden(true)
                Text(title)
                    .font(font)
                    .lineLimit(FolderChipMenu.labelLineLimit(for: dynamicTypeSize))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(color)
            .padding(.horizontal, ChatListStyle.folderMenuHorizontalPadding)
            .frame(maxWidth: .infinity, minHeight: ChatListStyle.folderMenuItemHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

/// A folder chip's capsule (MSGR-4.5-IOS): 36 pt, filled with the accent fade (MSGR-27.7-IOS) with `onAccent` text
/// when selected, outlined
/// otherwise; `isRinged` adds the 4 pt highlight ring outside it while its menu is open (MSGR-4.16-IOS).
struct FolderChipLabel: View {
    let title: String
    let isSelected: Bool
    var isRinged = false

    var body: some View {
        Text(title)
            .font(isSelected ? ChatListStyle.bodySemiBoldFont : ChatListStyle.bodyFont)
            .foregroundStyle(isSelected ? ChatListStyle.selectedChipText : ChatListStyle.chipText)
            .lineLimit(1)
            .padding(.horizontal, ChatListStyle.chipHorizontalPadding)
            .frame(minHeight: ChatListStyle.chipHeight)
            .background(
                isSelected ? AnyShapeStyle(ChatListStyle.selectedChipFill) : AnyShapeStyle(Color.clear),
                in: Capsule()
            )
            .overlay {
                if !isSelected {
                    Capsule().strokeBorder(ChatListStyle.chipBorder, lineWidth: ChatListStyle.hairline)
                }
            }
            .overlay {
                if isRinged {
                    Capsule()
                        .strokeBorder(ChatListStyle.folderChipRing, lineWidth: ChatListStyle.folderChipRingWidth)
                        .padding(-ChatListStyle.folderChipRingWidth)
                }
            }
    }
}

/// A user folder chip's press feedback: the label scales to 0.94 while held (160 ms ease-out).
struct FolderChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? ChatListStyle.folderChipPressedScale : 1)
            .animation(.easeOut(duration: ChatListStyle.folderChipPressAnimation), value: configuration.isPressed)
    }
}

/// Each user folder chip's capsule bounds by folder id, so the menu can anchor below the chip it belongs to.
struct FolderChipAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] {
        [:]
    }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}
