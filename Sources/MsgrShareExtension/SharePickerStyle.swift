import MsgrDesign
import SwiftUI

/// Every visual value the share sheet's conversation picker draws with (MSGR-28.4-IOS), each mapped to a MsgrDesign
/// token: no literal color or size is spelled here, and `SharePickerStyleTests` pins the values. Every tappable row and
/// button is at least `MsgrMetric.minHitTarget` (44 pt) tall. The extension has no bundled faces (they ship in the
/// app), so `MsgrFont.scaled` falls back to the system face at the design's sizes.
enum SharePickerStyle {
    // MARK: Screen

    static let background = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let headerHeight = MsgrMetric.navHeaderHeight
    static let titleSize = MsgrMetric.rowNameSize
    static let titleFace = MsgrFont.bodySemiBold
    static let titleColor = MsgrColor.text

    // MARK: Cancel

    static let cancelColor = MsgrColor.accent
    static let cancelFace = MsgrFont.bodyMedium
    static let cancelSize = MsgrMetric.bodySize
    static let cancelMinSize = MsgrMetric.minHitTarget

    // MARK: Rows

    static let rowMinHeight = MsgrMetric.minHitTarget
    static let rowHeight = MsgrMetric.settingsRowHeight
    static let rowBackground = MsgrColor.surface
    static let rowFace = MsgrFont.bodyMedium
    static let rowNameSize = MsgrMetric.rowNameSize
    static let rowNameColor = MsgrColor.text
    static let rowSpacing = MsgrMetric.rowSpacing
    static let rowCornerRadius = MsgrMetric.requestRowCornerRadius
    static let rowGap = MsgrMetric.hairline
    static let avatarSize = MsgrMetric.conversationAvatarSize
    static let avatarTextSize = MsgrMetric.conversationAvatarTextSize
    static let avatarFace = MsgrFont.bodySemiBold

    // MARK: Notices

    static let noticeFace = MsgrFont.bodyRegular
    static let noticeSize = MsgrMetric.bodySize
    static let noticeColor = MsgrColor.muted
}
