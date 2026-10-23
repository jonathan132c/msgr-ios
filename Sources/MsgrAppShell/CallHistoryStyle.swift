import MsgrDesign
import SwiftUI

/// Every visual value the Calls tab (MSGR-8.8-IOS) draws with, by semantic role, each mapped to an existing MsgrDesign
/// token. The design of record (design/msgr/Call.dc.html) shows only the in-call screen and no history list, so the
/// rows follow the chat list's row conventions (design/msgr/Main.dc.html: 68 pt rows, 48 pt circular initials avatar,
/// name over a muted detail line, trailing time); a design-system swap is a change to this one file. No literal color
/// or size is spelled here.
enum CallHistoryStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let headerHeight = MsgrMetric.headerHeight
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Rows

    /// A row is never below `minHitTarget` (it is the chat list's 68 pt row).
    static let rowHeight = max(MsgrMetric.rowHeight, MsgrMetric.minHitTarget)
    static let rowSpacing = MsgrMetric.rowSpacing
    static let rowTextSpacing = MsgrMetric.rowTextSpacing
    static let avatarSize = MsgrMetric.avatarSize
    static let avatarCornerRadius = MsgrMetric.avatarCornerRadius
    static let iconSize = MsgrMetric.smallIconSize
    static let iconSpacing = MsgrMetric.subtitleIconGap
    static let name = MsgrColor.text
    /// A missed call's name and detail line: the palette's warning color, as the call screen's End.
    static let missed = MsgrColor.warn
    static let detail = MsgrColor.muted
    static let time = MsgrColor.muted
    static let emptyText = MsgrColor.muted
    /// The failed state's line (the chat list's load-failure color) and its Try again button.
    static let errorText = MsgrColor.warn
    static let retry = MsgrColor.accent

    // MARK: Type

    static var nameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.rowNameSize)
    }

    static var detailFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.captionSize)
    }

    static var initialsFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    static func tint(_ index: Int) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[abs(index) % tints.count]
    }
}
