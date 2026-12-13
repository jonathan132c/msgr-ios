import MsgrDesign
import SwiftUI

/// The conversation column's values (MSGR-32.12-IOS, design/msgr/iPadMain.dc.html, the "Chats split view" artboard's
/// `main`), each mapped to a MsgrDesign token and read only through here. `ConversationStyle.swift` is at its file
/// length limit, so these live in this extension; `ConversationStyleColumnTests` pins the 460 / 280 bubble cap and the
/// header's values.
///
/// The header is 64 pt tall (24 pt leading, 16 pt trailing, 12 pt gap, a 1 pt `raised` bottom border): a 44 pt avatar
/// of radius 14, the name (17 pt, semibold) over the 13 pt muted subtitle, then Video call, Voice call and Chat info,
/// each a 44 pt button of radius 15 on the neutral fade (flat `surface` while disabled) holding a 20 pt icon.
extension ConversationStyle {
    // MARK: Column header

    static let columnHeaderHeight = MsgrMetric.splitConversationHeaderHeight
    static let columnHeaderGap = MsgrMetric.splitConversationHeaderGap
    static let columnHeaderPadding = EdgeInsets(
        top: 0, leading: MsgrMetric.splitConversationHeaderLeading, bottom: 0,
        trailing: MsgrMetric.splitConversationHeaderTrailing
    )
    static let columnBorder = MsgrColor.raised
    static let columnBorderWidth = MsgrMetric.splitConversationBorderWidth
    static let columnAvatarSize = MsgrMetric.splitConversationAvatarSize
    static let columnAvatarCornerRadius = MsgrMetric.splitConversationAvatarRadius
    static let columnNameSize = MsgrMetric.splitConversationNameSize
    static let columnButtonSize = MsgrMetric.splitConversationButtonSize
    static let columnButtonShape = RoundedRectangle(
        cornerRadius: MsgrMetric.splitConversationButtonRadius, style: .continuous
    )
    static let columnButtonFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let columnButtonIconSize = MsgrMetric.splitConversationButtonIconSize
    /// MSGR-32.5-IOS: Chat info while the inspector shows (`aria-pressed`): the accent fade under `onAccent`.
    static let columnButtonActiveFill = MsgrColor.accentFade
    static let columnButtonActiveInk = MsgrColor.onAccent

    /// The column header's name (Hanken 600, 17 pt).
    static var columnNameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: columnNameSize)
    }

    // MARK: Composer hint (MSGR-32.3-IOS)

    /// The "Return to send" hint after the field's text: 12 pt, muted, 10 pt gap (the artboard's composer `label`).
    static let composerHintSize = MsgrMetric.splitComposerHintSize
    static let composerHintGap = MsgrMetric.splitComposerHintGap
    static let composerHintInk = MsgrColor.muted
    /// The narrowest field the hint may leave beside it (the 44 pt field `splitDetailMinWidth` budgets for).
    static let composerHintMinField = MsgrMetric.minHitTarget
    static var composerHintFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: composerHintSize)
    }

    // MARK: Message list

    /// The bubbles' cap: 460 pt in the column, 280 pt on the compact screen.
    static func bubbleMaxWidth(for layout: ConversationChrome.Layout) -> CGFloat {
        layout == .column ? MsgrMetric.splitBubbleMaxWidth : bubbleMaxWidth
    }

    /// The message list's paddings: the column's 24 / 40 / 16 / 40, or the compact screen's.
    static func listPadding(for layout: ConversationChrome.Layout) -> EdgeInsets {
        switch layout {
        case .column:
            EdgeInsets(
                top: MsgrMetric.splitConversationListTop, leading: MsgrMetric.splitConversationListHorizontal,
                bottom: MsgrMetric.splitConversationListBottom, trailing: MsgrMetric.splitConversationListHorizontal
            )
        case .screen:
            EdgeInsets(
                top: listTopPadding, leading: listHorizontalPadding, bottom: listBottomPadding,
                trailing: listHorizontalPadding
            )
        }
    }
}
