import MsgrDesign
import SwiftUI

/// Every visual value of the iPad info inspector (MSGR-32.5-IOS, design/msgr/iPadGroupInfo.dc.html, the `aside`),
/// mapped only to MsgrDesign tokens — the one place to swap them for design-system tokens. Nothing here spells a
/// colour; the geometry is `MsgrMetric.inspector*` (Tokens+Inspector.swift).
///
/// The artboard's `aside`: 360 pt wide on `--surface-2` with a 1 pt `--raised` leading border; a 56 pt header (title
/// 17 pt / 600, a 44 pt Close button); a pane with a hero (80 pt tile, 24 pt name, 13 pt caption), a four-tile action
/// grid (64 pt tiles of radius 16 on the neutral fade), cards of 52 pt rows on `--surface` (radius 18), a members card
/// of 56 pt rows and the 48 pt Leave group button. The artboard fills that button with `--warn-tint`; MSGR-11.258-IOS
/// supersedes it with `warnSoft`, the repo's soft destructive button (MSGR-27.8-IOS, as `GroupInfoStyle.leaveFill`).
enum ConversationInspectorStyle {
    // MARK: Panel

    static let width = MsgrMetric.inspectorWidth
    /// The panel's fill (`--surface-2`).
    static let fill = MsgrColor.surface2
    /// The 1 pt leading border (`--raised`).
    static let border = MsgrColor.raised
    static let borderWidth = MsgrMetric.inspectorBorderWidth
    static let ink = MsgrColor.text
    static let mutedInk = MsgrColor.muted

    // MARK: Header

    static let headerHeight = MsgrMetric.inspectorHeaderHeight
    static let headerPadding = EdgeInsets(
        top: 0, leading: MsgrMetric.inspectorHeaderLeading, bottom: 0, trailing: MsgrMetric.inspectorHeaderTrailing
    )
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.inspectorTitleSize)
    }

    static let closeSize = MsgrMetric.inspectorCloseSize
    static let closeIconSize = MsgrMetric.inspectorCloseIconSize
    static let closeShape = RoundedRectangle(cornerRadius: MsgrMetric.inspectorCloseRadius, style: .continuous)

    // MARK: Pane and hero

    static let paneGap = MsgrMetric.inspectorPaneGap
    static let panePadding = EdgeInsets(
        top: MsgrMetric.inspectorPaneTop, leading: MsgrMetric.inspectorPaneHorizontal,
        bottom: MsgrMetric.inspectorPaneBottom, trailing: MsgrMetric.inspectorPaneHorizontal
    )
    static let heroGap = MsgrMetric.inspectorHeroGap
    static let heroAvatarSize = MsgrMetric.inspectorHeroAvatarSize
    static let heroAvatarRadius = MsgrMetric.inspectorHeroAvatarRadius
    static var heroInitialsFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.inspectorHeroInitialsSize)
    }

    static let heroNameTop = MsgrMetric.inspectorHeroNameTop
    static var heroNameFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: MsgrMetric.inspectorHeroNameSize)
    }

    static var captionFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.inspectorCaptionSize)
    }

    // MARK: Action grid

    static let actionColumns = MsgrMetric.inspectorActionColumns
    static let actionGap = MsgrMetric.inspectorActionGap
    static let actionHeight = MsgrMetric.inspectorActionHeight
    static let actionShape = RoundedRectangle(cornerRadius: MsgrMetric.inspectorActionRadius, style: .continuous)
    static let actionInnerGap = MsgrMetric.inspectorActionInnerGap
    static let actionIconSize = MsgrMetric.inspectorActionIconSize
    /// A tile's fill: the neutral fade (flat `surface` while disabled).
    static let actionFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let activeInk = MsgrColor.onAccent

    /// The Mute tile's fill (`muteBg`): the accent fade while muted, the neutral fade otherwise.
    static func muteFill(isMuted: Bool) -> MsgrAccentFill {
        .fade(isMuted ? MsgrColor.accentFade : MsgrColor.neutralFade)
    }

    /// The Mute tile's ink (`muteFg`): `onAccent` while muted, `text` otherwise.
    static func muteInk(isMuted: Bool) -> Color {
        isMuted ? activeInk : ink
    }

    // MARK: Cards

    static let cardFill = MsgrColor.surface
    static let cardShape = RoundedRectangle(cornerRadius: MsgrMetric.inspectorCardRadius, style: .continuous)
    static let rowHeight = MsgrMetric.inspectorRowHeight
    static let rowPadding = MsgrMetric.inspectorRowPadding
    static let rowGap = MsgrMetric.inspectorRowGap
    static let rowIconSize = MsgrMetric.inspectorRowIconSize
    static let dividerInset = MsgrMetric.inspectorDividerInset
    static let dividerHeight = MsgrMetric.inspectorDividerHeight
    static let dividerFill = MsgrColor.raised

    static var rowFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    static var rowStrongFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    // MARK: Members

    static let membersHeaderPadding = MsgrMetric.inspectorMembersHeaderPadding
    static var membersHeaderFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.inspectorCaptionSize)
    }

    /// See all keeps a 44 pt hit area (the artboard draws a 24 pt target).
    static let seeAllMinHeight = MsgrMetric.minHitTarget
    static let memberRowHeight = MsgrMetric.inspectorMemberRowHeight
    static let memberAvatarSize = MsgrMetric.inspectorMemberAvatarSize
    static let memberAvatarRadius = MsgrMetric.inspectorMemberAvatarRadius
    static let memberAvatarShape = RoundedRectangle(cornerRadius: memberAvatarRadius, style: .continuous)
    static var memberInitialsFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.inspectorMemberInitialsSize)
    }

    static let addIconSize = MsgrMetric.inspectorAddIconSize
    /// The Add members tile's dashed outline (`1px dashed var(--line-strong)`).
    static let addBorder = MsgrColor.timerInactiveRing
    static let addBorderWidth = MsgrMetric.inspectorAddBorderWidth
    static let addDash = MsgrMetric.inspectorAddDash

    // MARK: Leave group

    static let leaveHeight = MsgrMetric.inspectorLeaveHeight
    static let leaveShape = RoundedRectangle(cornerRadius: MsgrMetric.inspectorLeaveRadius, style: .continuous)
    /// `warnSoft`, like the pushed screen's `GroupInfoStyle.leaveFill` (MSGR-27.8-IOS: a soft destructive button).
    static let leaveFill = MsgrColor.warnSoft
    static let leaveInk = MsgrColor.warn
    static let failureInk = MsgrColor.warn

    // MARK: Load failure

    /// The Try again button under the load-failure line (MSGR-11.258-IOS): a 44 pt neutral button, no new colour.
    static let retryMinHeight = MsgrMetric.minHitTarget
    static let retryFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let retryShape = cardShape
    static let retryInk = ink
}
