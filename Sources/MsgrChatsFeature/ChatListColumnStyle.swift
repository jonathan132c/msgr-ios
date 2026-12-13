import MsgrDesign
import SwiftUI

/// Every visual value of the iPad chat list column (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html, the "Chats split
/// view" artboard's chat list `section`), each mapped to a MsgrDesign token — the one place to swap them for
/// design-system tokens. Views read colours, faces and sizes only through here; `ChatListColumnStyleTests` pins them.
///
/// The column: a 56 pt header (the sidebar toggle, the 28 pt title, the 44 pt New message button on the accent fade),
/// the 44 pt search field on `surface`, then the list pane holding the message-request banner on the neutral fade and
/// the conversation rows, the selected one filled with `surface` in a radius-18 shape. MSGR-32.3-IOS adds the New
/// message button's "New message (⌘N)" tooltip and the search field's ⌘F chip.
enum ChatListColumnStyle {
    // MARK: Column

    static let background = MsgrColor.background
    static let border = MsgrColor.raised
    static let borderWidth = MsgrMetric.sidebarBorderWidth
    static let width = MsgrMetric.splitContentColumnWidth

    // MARK: Header

    static let headerHeight = MsgrMetric.splitChatsHeaderHeight
    static let headerGap = MsgrMetric.splitChatsHeaderGap
    static let headerPadding = EdgeInsets(
        top: 0, leading: MsgrMetric.splitChatsHeaderLeading, bottom: 0, trailing: MsgrMetric.splitChatsHeaderTrailing
    )
    static let titleInk = MsgrColor.text
    static let titleSize = MsgrMetric.splitChatsTitleSize
    static let titleTracking = MsgrMetric.splitChatsTitleTracking
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: titleSize)
    }

    static let newMessageSize = MsgrMetric.splitChatsNewMessageSize
    static let newMessageShape = RoundedRectangle(
        cornerRadius: MsgrMetric.splitChatsNewMessageRadius, style: .continuous
    )
    static let newMessageFill = MsgrColor.accentFade
    static let newMessageInk = MsgrColor.onAccent
    static let newMessageIconSize = MsgrMetric.splitChatsNewMessageIconSize
    static let newMessageSymbol = "square.and.pencil"
    static let newMessageLabel = "New message"
    /// The button's pointer-hover tooltip (the artboard's `title="New message (⌘N)"`), built from the registered
    /// shortcut so the two can never disagree.
    static let newMessageTooltip =
        "\(ChatListKeyboardShortcut.newMessage.title) (\(ChatListKeyboardShortcut.newMessage.glyph))"

    // MARK: Search

    static let searchPrompt = "Search on this device"
    static let searchPadding = EdgeInsets(
        top: MsgrMetric.splitChatsSearchTop, leading: MsgrMetric.splitChatsSearchHorizontal,
        bottom: MsgrMetric.splitChatsSearchBottom, trailing: MsgrMetric.splitChatsSearchHorizontal
    )
    static let searchHeight = MsgrMetric.splitChatsSearchHeight
    static let searchShape = RoundedRectangle(cornerRadius: MsgrMetric.splitChatsSearchRadius, style: .continuous)
    static let searchFill = MsgrColor.surface
    static let searchInnerPadding = MsgrMetric.splitChatsSearchPadding
    static let searchGap = MsgrMetric.splitChatsSearchGap
    static let searchIconSize = MsgrMetric.splitChatsSearchIconSize
    static let searchPlaceholder = MsgrColor.muted
    static let searchText = MsgrColor.text

    /// The ⌘F chip after the field (MSGR-32.3-IOS): 12 pt JetBrains Mono, padding 2 / 6, a 1 pt `--line` border,
    /// radius 6, in the field's muted ink. Its text is the registered ⌘F shortcut's.
    static let searchHintText = ChatListKeyboardShortcut.search.glyph
    static let searchHintSize = MsgrMetric.splitChatsSearchHintSize
    static var searchHintFont: Font {
        MsgrFont.scaled(MsgrFont.monoMedium, size: searchHintSize)
    }

    static let searchHintInk = MsgrColor.muted
    static let searchHintBorder = MsgrColor.border
    static let searchHintBorderWidth = MsgrMetric.splitChatsSearchHintBorderWidth
    static let searchHintShape = RoundedRectangle(
        cornerRadius: MsgrMetric.splitChatsSearchHintRadius, style: .continuous
    )
    static let searchHintPadding = EdgeInsets(
        top: MsgrMetric.splitChatsSearchHintVertical, leading: MsgrMetric.splitChatsSearchHintHorizontal,
        bottom: MsgrMetric.splitChatsSearchHintVertical, trailing: MsgrMetric.splitChatsSearchHintHorizontal
    )

    // MARK: List pane

    static let listPadding = EdgeInsets(
        top: 0, leading: MsgrMetric.splitChatsListHorizontal, bottom: MsgrMetric.splitChatsListBottom,
        trailing: MsgrMetric.splitChatsListHorizontal
    )
    static let rowGap = MsgrMetric.splitChatsRowGap
    static let rowPadding = MsgrMetric.splitChatsRowPadding
    /// The selected row's rest fill (`--surface`) and its shape (radius 18).
    static let selectedRowFill = MsgrColor.surface
    static let rowShape = RoundedRectangle(cornerRadius: MsgrMetric.splitChatsRowRadius, style: .continuous)

    // MARK: Message-request banner

    static let requestHeight = MsgrMetric.splitChatsRequestHeight
    static let requestBottom = MsgrMetric.splitChatsRequestBottom
    static let requestPadding = MsgrMetric.splitChatsRequestPadding
    static let requestShape = RoundedRectangle(cornerRadius: MsgrMetric.splitChatsRequestRadius, style: .continuous)
    static let requestFill = MsgrColor.neutralFade
    static let requestTile = MsgrMetric.splitChatsRequestIconTile
    static let requestTileShape = RoundedRectangle(
        cornerRadius: MsgrMetric.splitChatsRequestIconRadius, style: .continuous
    )
    /// The icon tile's fill is the artboard's `--line`.
    static let requestTileFill = MsgrColor.border
    static let requestIconSize = MsgrMetric.splitChatsRequestIconSize
    static let requestTextGap = MsgrMetric.splitChatsRequestTextGap
    static let requestChevronSize = MsgrMetric.splitChatsRequestChevron
    static let requestTitleInk = MsgrColor.text
    static let requestSubtitleInk = MsgrColor.muted
    static let requestGap = MsgrMetric.rowSpacing
}
