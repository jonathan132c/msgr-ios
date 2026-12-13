import MsgrDesign
import SwiftUI

/// Every visual value of the iPad New message form sheet (MSGR-32.6-IOS, design/msgr/iPadNewMessage.dc.html), each
/// mapped to a MsgrDesign token — the ONE place to swap them for design-system tokens. The views read colours, faces
/// and sizes only through here; `NewMessageSheetStyleTests` pins them. The sheet is 540 × 660 pt, radius 24, on `--bg`
/// with a 1 pt `--line` border; a 60 pt header (Cancel, the centred title), the 44 pt search field on `--surface`, then
/// the scrolling pane of 56 pt rows (the action rows on the neutral fade, the contacts on the avatar tints).
enum NewMessageSheetStyle {
    // MARK: Sheet

    static let width = MsgrMetric.newMessageSheetWidth
    static let height = MsgrMetric.newMessageSheetHeight
    static let background = MsgrColor.background
    static let border = MsgrColor.border
    static let borderWidth = MsgrMetric.newMessageSheetBorderWidth
    static let shape = RoundedRectangle(cornerRadius: MsgrMetric.newMessageSheetRadius, style: .continuous)
    static let cornerRadius = MsgrMetric.newMessageSheetRadius
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header

    static let headerHeight = MsgrMetric.newMessageHeaderHeight
    static let headerSideColumn = MsgrMetric.newMessageHeaderSideColumn
    static let headerPadding = MsgrMetric.newMessageHeaderPadding
    static let headerBorder = MsgrColor.raised
    static let headerBorderWidth = MsgrMetric.newMessageHeaderBorderWidth
    static let cancelPadding = MsgrMetric.newMessageCancelPadding
    static let cancelShape = RoundedRectangle(cornerRadius: MsgrMetric.newMessageCancelRadius, style: .continuous)
    static let titleInk = MsgrColor.text
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.newMessageTitleSize)
    }

    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    // MARK: Search

    static let searchPadding = EdgeInsets(
        top: MsgrMetric.newMessageSearchTop, leading: MsgrMetric.newMessageSearchHorizontal,
        bottom: MsgrMetric.newMessageSearchBottom, trailing: MsgrMetric.newMessageSearchHorizontal
    )
    static let searchHeight = MsgrMetric.newMessageSearchHeight
    static let searchShape = RoundedRectangle(cornerRadius: MsgrMetric.newMessageSearchRadius, style: .continuous)
    static let searchFill = MsgrColor.surface
    static let searchInnerPadding = MsgrMetric.newMessageSearchPadding
    static let searchGap = MsgrMetric.newMessageSearchGap
    static let searchIconSize = MsgrMetric.newMessageSearchIconSize
    static let searchPlaceholder = MsgrColor.muted
    static let searchText = MsgrColor.text

    // MARK: Pane and rows

    static let paneInsets = EdgeInsets(
        top: MsgrMetric.newMessagePaneTop, leading: MsgrMetric.newMessagePaneHorizontal,
        bottom: MsgrMetric.newMessagePaneBottom, trailing: MsgrMetric.newMessagePaneHorizontal
    )
    static let rowHeight = MsgrMetric.newMessageRowHeight
    static let rowPadding = MsgrMetric.newMessageRowPadding
    static let rowShape = RoundedRectangle(cornerRadius: MsgrMetric.newMessageRowRadius, style: .continuous)
    static let rowGap = MsgrMetric.newMessageRowGap
    static let rowInk = MsgrColor.text
    /// A row's text: name / action label in Hanken 600 at the body size, the handle in the muted caption.
    static var rowFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    static var handleFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.newMessageSectionSize)
    }

    static let handleInk = MsgrColor.muted
    static let tileSize = MsgrMetric.newMessageTileSize
    static let tileShape = RoundedRectangle(cornerRadius: MsgrMetric.newMessageTileRadius, style: .continuous)
    static let tileIconSize = MsgrMetric.newMessageTileIconSize
    /// The action rows' tile (`--neutral-fade`) and its glyph ink.
    static let actionTileFill = MsgrColor.neutralFade
    static let actionTileInk = MsgrColor.text
    static var initialsFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.newMessageTileInitialsSize)
    }

    static func tint(forIndex index: Int) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[index % tints.count]
    }

    // MARK: Section label and empty state

    static let sectionInsets = EdgeInsets(
        top: MsgrMetric.newMessageSectionTop, leading: MsgrMetric.newMessageSectionHorizontal,
        bottom: MsgrMetric.newMessageSectionBottom, trailing: MsgrMetric.newMessageSectionHorizontal
    )
    static let sectionInk = MsgrColor.muted
    static var sectionFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.newMessageSectionSize)
    }

    static let emptyInsets = EdgeInsets(
        top: MsgrMetric.newMessageEmptyVertical, leading: MsgrMetric.newMessageEmptyHorizontal,
        bottom: MsgrMetric.newMessageEmptyVertical, trailing: MsgrMetric.newMessageEmptyHorizontal
    )
    static let emptyInk = MsgrColor.muted
    static var emptyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.newMessageEmptySize)
    }

    /// `line-height: 18px` on a 13 pt face: the extra leading between lines.
    static let emptyLineSpacing = MsgrMetric.newMessageEmptyLineHeight - MsgrMetric.newMessageEmptySize

    static let errorInk = MsgrColor.warn
}
