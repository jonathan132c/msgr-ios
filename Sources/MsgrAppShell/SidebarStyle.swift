import MsgrDesign
import SwiftUI

/// Every visual value of the regular-width shell's sidebar (MSGR-32.1-IOS, design/msgr/iPadMain.dc.html, the "Chats
/// split view" artboard), mapped only to MsgrDesign tokens — the one place to swap them for design-system tokens.
///
/// The artboard's sidebar: 248 pt wide on `--surface-2` with a 1 pt `--raised` trailing border and 8 / 12 / 20 / 12
/// padding; the profile row ("You" / "Profile and username", a 40 pt accent-fade tile); a 10 pt gap; then one 44 pt
/// row per destination, the selected one filled with `--surface` in the 600 weight. Its Folders section is
/// `SidebarStyle+Folders` (MSGR-32.12-IOS); the bottom-pinned linked-device footer (MSGR-32.2-IOS) is drawn on an
/// iPad only.
enum SidebarStyle {
    static let width = MsgrMetric.sidebarWidth
    static let padding = EdgeInsets(
        top: MsgrMetric.sidebarPaddingTop,
        leading: MsgrMetric.sidebarPaddingLeading,
        bottom: MsgrMetric.sidebarPaddingBottom,
        trailing: MsgrMetric.sidebarPaddingTrailing
    )
    static let fill = MsgrColor.sidebarFill
    static let border = MsgrColor.raised
    static let borderWidth = MsgrMetric.sidebarBorderWidth
    static let rowGap = MsgrMetric.sidebarRowGap

    // MARK: Profile row

    static let profileTitle = "You"
    static let profileSubtitle = "Profile and username"
    static let profileInitial = "Y"
    static let profileRowHeight = MsgrMetric.sidebarProfileRowHeight
    static let profileRowPadding = MsgrMetric.sidebarProfileRowPadding
    static let profileRowShape = RoundedRectangle(cornerRadius: MsgrMetric.sidebarProfileRowRadius, style: .continuous)
    static let profileAvatarSize = MsgrMetric.sidebarProfileAvatarSize
    static let profileAvatarShape = RoundedRectangle(
        cornerRadius: MsgrMetric.sidebarProfileAvatarRadius, style: .continuous
    )
    static let profileAvatarFill = MsgrColor.accentFade
    static let profileAvatarInk = MsgrColor.onAccent
    static let profileSpacing = MsgrMetric.sidebarProfileSpacing
    static let profileTextSpacing = MsgrMetric.sidebarProfileTextSpacing
    static let profileGap = MsgrMetric.sidebarProfileGap
    static let profileTitleFont = MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    static let profileSubtitleFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.captionSize)
    static let profileSubtitleInk = MsgrColor.muted

    // MARK: Destination rows

    static let rowHeight = MsgrMetric.sidebarRowHeight
    static let rowPadding = MsgrMetric.sidebarRowPadding
    static let rowShape = RoundedRectangle(cornerRadius: MsgrMetric.sidebarRowRadius, style: .continuous)
    static let rowSpacing = MsgrMetric.sidebarRowSpacing
    static let rowIconSize = MsgrMetric.sidebarRowIconSize
    static let rowInk = MsgrColor.text
    /// The selected row's rest fill (`--surface`); an unselected row shows `raised` only while held.
    static let selectedRowFill = MsgrColor.surface

    static func rowFont(selected: Bool) -> Font {
        MsgrFont.scaled(selected ? MsgrFont.bodySemiBold : MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    // MARK: Linked-device footer (MSGR-32.2-IOS)

    static let linkedFooter = "This iPad is a linked device. Messages are end-to-end encrypted."
    static let footerSymbol = "lock"
    static let footerFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.captionSize)
    static let footerInk = MsgrColor.muted
    static let footerSpacing = MsgrMetric.sidebarFooterSpacing
    static let footerPadding = MsgrMetric.sidebarFooterPadding
    static let footerIconSize = MsgrMetric.sidebarFooterIconSize
    static let footerLineSpacing = MsgrMetric.sidebarFooterLineSpacing

    /// Only a linked iPad draws the footer; a phone's regular layout (an unfolded iPhone Duo) never does.
    static func showsLinkedFooter(for mode: AccountMode) -> Bool {
        mode == .pad
    }

    // MARK: Hide / Show sidebar

    static let toggleSize = MsgrMetric.sidebarToggleSize
    static let toggleShape = RoundedRectangle(cornerRadius: MsgrMetric.sidebarToggleRadius, style: .continuous)
    static let toggleIconSize = MsgrMetric.sidebarToggleIconSize
    static let toggleInk = MsgrColor.text
    static let toggleSymbol = "sidebar.left"

    // MARK: Columns

    /// The content and detail columns' background (the artboard's `--bg`).
    static let columnBackground = MsgrColor.background
    static let contentColumnWidth = MsgrMetric.splitContentColumnWidth
    /// The narrowest detail column laid out (MSGR-32.11-IOS); see `MsgrMetric.splitDetailMinWidth`.
    static let detailMinWidth = MsgrMetric.splitDetailMinWidth
    /// The detail column's text while no conversation is open.
    static let detailPlaceholder = "Select or start a new conversation"

    /// How the regular layout splits `width` (MSGR-32.11-IOS).
    struct Columns: Equatable {
        /// Whether the detail column is laid out beside the content column.
        let showsDetail: Bool
        /// The content column's width: the artboard's 340 pt beside a detail column, else everything the sidebar
        /// leaves.
        let contentWidth: CGFloat
        /// MSGR-32.5-IOS: the info inspector is laid out inside the detail column; the sidebar is closed meanwhile.
        var showsInspector = false

        /// Whether the sidebar is drawn: asked for (`requested`) and not given up for the inspector.
        func showsSidebar(requested: Bool) -> Bool {
            requested && !showsInspector
        }
    }

    /// Three columns while the detail column keeps at least `detailMinWidth`; otherwise the sidebar (when shown) and a
    /// content column filling the rest. Decided from the width the regular layout is given, never the device.
    ///
    /// MSGR-32.5-IOS: while `chatInfoOpen` and `inspectorFits(width:)`, the sidebar gives way — the chat list column
    /// narrows to 320 pt, the detail column holds the conversation and the 360 pt inspector, and `showsInspector` is
    /// set. Otherwise the result is exactly the MSGR-32.11-IOS one (Chat info then pushes inside the column).
    static func columns(width: CGFloat, sidebarVisible: Bool, chatInfoOpen: Bool = false) -> Columns {
        if chatInfoOpen, inspectorFits(width: width) {
            return Columns(showsDetail: true, contentWidth: inspectorChatListWidth, showsInspector: true)
        }
        let besideSidebar = max(0, width - (sidebarVisible ? self.width : 0))
        if besideSidebar - contentColumnWidth >= detailMinWidth {
            return Columns(showsDetail: true, contentWidth: contentColumnWidth)
        }
        return Columns(showsDetail: false, contentWidth: besideSidebar)
    }

    /// The chat list column's width beside the inspector (the artboard's 320 pt).
    static let inspectorChatListWidth = MsgrMetric.inspectorChatListWidth
    /// The inspector's width (the artboard's 360 pt).
    static let inspectorWidth = MsgrMetric.inspectorWidth

    /// Whether a window `width` wide keeps the conversation at least `detailMinWidth` wide beside the 320 pt chat list
    /// and the 360 pt inspector (from 904 pt). Decided from the width alone, never the device or the orientation.
    ///
    /// MSGR-11.258-IOS: a review nit asked for the inspector below 904 pt; it is declined, by design (MSGR-32.5-IOS).
    /// At 834 pt (an iPad Pro 11-inch in portrait) the conversation beside the 320 pt list and the 360 pt inspector
    /// would be 154 pt, under the 224 pt `detailMinWidth` the composer needs, so Chat info keeps the MSGR-32.12-IOS
    /// push there. `SidebarStyleInspectorTests` pins 904 / 903 / 834 / 669.
    static func inspectorFits(width: CGFloat) -> Bool {
        width - inspectorChatListWidth - inspectorWidth >= detailMinWidth
    }

    /// The toggle bar above the content column's screen: the artboard's header row padding (`0 16px 0 12px`), mapped
    /// to the existing screen and row insets.
    static let toggleBarLeading = MsgrMetric.sidebarRowPadding
}
