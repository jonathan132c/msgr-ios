import MsgrDesign
import SwiftUI

/// Every visual value of the regular-width Settings split (MSGR-32.7-IOS, design/msgr/iPadSettings.dc.html), mapped
/// only to MsgrDesign tokens — the one place to swap them for design-system tokens.
///
/// The artboard: a full-window two-column layout with no sidebar. A 380 pt list column on `--surface-2` with a 1 pt
/// `--raised` trailing border (a 56 pt top bar holding the 44 pt "< Chats" link, then the 30 pt "Settings" title, the
/// 76 pt profile row and one `--surface` card per group of 44 pt rows, the selected row filled with `--accent-fade`),
/// beside a detail column padded 12 / 56 / 20 / 56 on `--bg`.
enum SettingsSplitStyle {
    // MARK: List column

    static let listWidth = MsgrMetric.settingsSplitListWidth
    static let listFill = MsgrColor.sidebarFill
    static let border = MsgrColor.raised
    static let borderWidth = MsgrMetric.settingsSplitBorderWidth
    static let paneGap = MsgrMetric.settingsSplitPaneGap
    static let panePadding = EdgeInsets(
        top: 0,
        leading: MsgrMetric.settingsSplitPanePaddingHorizontal,
        bottom: MsgrMetric.settingsSplitPanePaddingBottom,
        trailing: MsgrMetric.settingsSplitPanePaddingHorizontal
    )

    // MARK: Top bar and "< Chats"

    static let backTitle = "Chats"
    static let backSymbol = "chevron.left"
    static let topBarHeight = MsgrMetric.settingsSplitTopBarHeight
    static let topBarPadding = EdgeInsets(
        top: 0,
        leading: MsgrMetric.settingsSplitTopBarLeading,
        bottom: 0,
        trailing: MsgrMetric.settingsSplitTopBarTrailing
    )
    static let backHeight = MsgrMetric.settingsSplitBackHeight
    static let backPadding = EdgeInsets(
        top: 0,
        leading: MsgrMetric.settingsSplitBackPaddingLeading,
        bottom: 0,
        trailing: MsgrMetric.settingsSplitBackPaddingTrailing
    )
    static let backShape = RoundedRectangle(cornerRadius: MsgrMetric.settingsSplitBackRadius, style: .continuous)
    static let backIconSize = MsgrMetric.settingsSplitBackIconSize
    static let backGap = MsgrMetric.settingsSplitBackGap
    static let backFont = MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    static let backInk = MsgrColor.text

    // MARK: Title

    static let title = "Settings"
    static let titleFont = MsgrFont.scaled(MsgrFont.displayBold, size: MsgrMetric.settingsSplitTitleSize)
    static let titleTracking = MsgrMetric.settingsSplitTitleTracking
    static let titleInset = MsgrMetric.settingsSplitTitleInset
    static let titleInk = MsgrColor.text

    // MARK: Profile row

    static let profileTitle = "You"
    static let profileSubtitle = "Name, photo and username"
    static let profileInitial = "Y"
    static let profileRowMinHeight = MsgrMetric.settingsSplitProfileRowMinHeight
    static let profileRowPadding = MsgrMetric.settingsSplitProfileRowPadding
    static let profileRowShape = RoundedRectangle(
        cornerRadius: MsgrMetric.settingsSplitProfileRowRadius, style: .continuous
    )
    static let profileCardFill = MsgrColor.surface
    static let profileAvatarSize = MsgrMetric.settingsSplitProfileAvatarSize
    static let profileAvatarShape = RoundedRectangle(
        cornerRadius: MsgrMetric.settingsSplitProfileAvatarRadius, style: .continuous
    )
    static let profileAvatarFill = MsgrColor.accentFade
    static let profileAvatarInk = MsgrColor.onAccent
    static let profileSpacing = MsgrMetric.settingsSplitProfileSpacing
    static let profileTextSpacing = MsgrMetric.settingsSplitProfileTextSpacing
    static let profileInitialFont = MsgrFont.scaled(
        MsgrFont.bodySemiBold, size: MsgrMetric.settingsSplitProfileInitialSize
    )
    static let profileTitleFont = MsgrFont.scaled(
        MsgrFont.bodySemiBold, size: MsgrMetric.settingsSplitProfileTitleSize
    )
    static let profileSubtitleFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.settingsSplitMetaSize)
    static let profileInk = MsgrColor.text
    static let profileSubtitleInk = MsgrColor.muted
    static let profileChevronSymbol = "chevron.right"
    static let profileChevronSize = MsgrMetric.settingsSplitProfileChevronSize

    // MARK: Group cards and rows

    static let groupFill = MsgrColor.surface
    static let groupShape = RoundedRectangle(cornerRadius: MsgrMetric.settingsSplitGroupRadius, style: .continuous)
    static let groupPadding = MsgrMetric.settingsSplitGroupPadding
    static let rowHeight = MsgrMetric.settingsSplitRowHeight
    static let rowPadding = MsgrMetric.settingsSplitRowPadding
    static let rowShape = RoundedRectangle(cornerRadius: MsgrMetric.settingsSplitRowRadius, style: .continuous)
    static let rowSpacing = MsgrMetric.settingsSplitRowSpacing
    static let rowInk = MsgrColor.text
    static let metaInk = MsgrColor.muted
    /// The selected row's rest fill (`--accent-fade`); an unselected row shows `raised` only while held.
    static let selectedRowFill = MsgrColor.accentFade
    static let selectedInk = MsgrColor.onAccent
    static let selectedMetaInk = MsgrColor.onAccentMuted
    static let metaFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.settingsSplitMetaSize)

    static func rowFont(selected: Bool) -> Font {
        MsgrFont.scaled(selected ? MsgrFont.bodySemiBold : MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    // MARK: Detail column

    static let detailBackground = MsgrColor.background
    static let detailPadding = EdgeInsets(
        top: MsgrMetric.settingsSplitDetailPaddingTop,
        leading: MsgrMetric.settingsSplitDetailPaddingHorizontal,
        bottom: MsgrMetric.settingsSplitDetailPaddingBottom,
        trailing: MsgrMetric.settingsSplitDetailPaddingHorizontal
    )
    static let detailGap = MsgrMetric.settingsSplitDetailGap
    static let pageTitleFont = MsgrFont.scaled(MsgrFont.displayBold, size: MsgrMetric.settingsSplitPageTitleSize)
    static let pageTitleTracking = MsgrMetric.settingsSplitPageTitleTracking
    static let pageTitlePadding = EdgeInsets(
        top: MsgrMetric.settingsSplitPageTitleTop,
        leading: MsgrMetric.settingsSplitPageTitleHorizontal,
        bottom: MsgrMetric.settingsSplitPageTitleBottom,
        trailing: MsgrMetric.settingsSplitPageTitleHorizontal
    )
}
