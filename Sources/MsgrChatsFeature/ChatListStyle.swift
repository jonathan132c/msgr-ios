import MsgrDesign
import SwiftUI

/// Every visual value the chat list draws with, by semantic role, each mapped to a MsgrDesign token
/// (design/msgr/Main.dc.html). Views read colors, faces and sizes ONLY through here, so a design-system swap is a
/// change to this one file (or to Tokens.swift), and `ChatListStyleTests` pins the values the acceptance criteria name.
/// No literal color or size is spelled here.
///
/// Deliberate deviations from the artboard, following the ticket: the search field sits on `surface2` (the artboard
/// draws `surface`) with radius 16, and avatars are circles (the artboard draws 16 pt rounded squares).
enum ChatListStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let headerHeight = MsgrMetric.headerHeight
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Title and header buttons

    /// The title's family (it renders through `MsgrScreenTitle` in `MsgrFont.displayBold`).
    static let titleFamily = MsgrFont.display
    static let headerButtonBackground = MsgrColor.surface
    static let headerButtonForeground = MsgrColor.text
    static let headerButtonSize = MsgrMetric.headerButtonSize
    static let headerButtonCornerRadius = MsgrMetric.headerButtonCornerRadius
    static let iconSize = MsgrMetric.iconSize

    // MARK: Search

    static let searchBackground = MsgrColor.surface2
    static let searchPlaceholder = MsgrColor.muted
    static let searchText = MsgrColor.text
    static let searchHeight = MsgrMetric.searchFieldHeight
    static let searchCornerRadius = MsgrMetric.searchCornerRadius

    // MARK: Chips

    static let selectedChipFill = MsgrColor.accent
    static let selectedChipText = MsgrColor.onAccent
    static let chipText = MsgrColor.text
    static let chipBorder = MsgrColor.border
    static let newFolderForeground = MsgrColor.muted
    static let chipHeight = MsgrMetric.chipHeight
    static let chipCornerRadius = MsgrMetric.chipCornerRadius
    static let chipSpacing = MsgrMetric.chipSpacing

    // MARK: Message-request row

    static let requestBackground = MsgrColor.surface
    static let requestIconBackground = MsgrColor.border
    static let requestTitle = MsgrColor.text
    static let requestSubtitle = MsgrColor.muted
    static let requestRowHeight = MsgrMetric.requestRowHeight
    static let requestCornerRadius = MsgrMetric.requestRowCornerRadius
    static let requestIconSize = MsgrMetric.requestIconSize
    static let requestIconCornerRadius = MsgrMetric.requestIconCornerRadius

    // MARK: Conversation rows

    static let rowHeight = MsgrMetric.rowHeight
    static let rowSpacing = MsgrMetric.rowSpacing
    static let avatarSize = MsgrMetric.avatarSize
    static let avatarCornerRadius = MsgrMetric.avatarCornerRadius
    static let noteToSelfTint = MsgrAvatarTint(background: MsgrColor.surface2, foreground: MsgrColor.text)
    static let name = MsgrColor.text
    static let preview = MsgrColor.muted
    static let time = MsgrColor.muted
    static let unreadTime = MsgrColor.accent
    static let badgeFill = MsgrColor.accent
    static let badgeText = MsgrColor.onAccent
    static let badgeSize = MsgrMetric.badgeSize
    /// The verified contact's check after the name (MSGR-2.7-IOS): the conversation header's accent check and size.
    static let verified = MsgrColor.accent
    static let verifiedIconSize = MsgrMetric.verifiedIconSize

    // MARK: Floating New message button

    static let fabFill = MsgrColor.accent
    static let fabForeground = MsgrColor.onAccent
    static let fabSize = MsgrMetric.fabSize
    static let fabCornerRadius = MsgrMetric.fabCornerRadius
    static let fabBottomInset = MsgrMetric.fabBottomInset

    // MARK: Spacing

    static let sectionSpacing = MsgrMetric.sectionSpacing
    static let chipRowBottomSpacing = MsgrMetric.chipRowBottomSpacing
    static let chipHorizontalPadding = MsgrMetric.chipHorizontalPadding
    static let searchHorizontalPadding = MsgrMetric.searchHorizontalPadding
    static let searchIconSpacing = MsgrMetric.searchIconSpacing
    static let searchIconSize = MsgrMetric.searchIconSize
    static let headerButtonSpacing = MsgrMetric.headerButtonSpacing
    static let requestRowInset = MsgrMetric.requestRowInset
    static let requestRowPadding = MsgrMetric.requestRowPadding
    static let requestRowBottomSpacing = MsgrMetric.requestRowBottomSpacing
    static let smallIconSize = MsgrMetric.smallIconSize
    static let fabIconSize = MsgrMetric.fabIconSize
    static let rowTextSpacing = MsgrMetric.rowTextSpacing
    static let badgePadding = MsgrMetric.badgePadding
    static let requestTextSpacing = MsgrMetric.requestTextSpacing
    static let chevronSize = MsgrMetric.chevronSize
    static let hairline = MsgrMetric.hairline
    static let dashLength = MsgrMetric.dashLength
    /// How far a chip's 44 pt hit area overhangs its 36 pt capsule, above and below.
    static let chipHitSlop = (minHitTarget - chipHeight) / 2

    // MARK: Type

    static let titleSize = MsgrMetric.titleSize
    static let bodySize = MsgrMetric.bodySize
    static let nameSize = MsgrMetric.rowNameSize
    static let captionSize = MsgrMetric.captionSize
    static let errorText = MsgrColor.warn

    static func tint(for row: ChatRow) -> MsgrAvatarTint {
        if row.isNoteToSelf {
            return noteToSelfTint
        }
        let tints = MsgrColor.avatarTints
        return tints[row.tintIndex % tints.count]
    }

    /// Body copy (Hanken 400).
    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: bodySize)
    }

    /// Emphasised body copy (Hanken 600): chip labels, the request title, avatar initials.
    static var bodySemiBoldFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: bodySize)
    }

    /// A conversation's name (Hanken 600, 16 pt).
    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: nameSize)
    }

    /// Row times and the request subtitle (Hanken 400, 13 pt).
    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: captionSize)
    }

    /// The unread badge's count (Hanken 600, 13 pt).
    static var badgeFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: captionSize)
    }
}
