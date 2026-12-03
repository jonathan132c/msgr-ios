import MsgrDesign
import SwiftUI

/// Every visual value the Linked devices screen and its scanner draw with (MSGR-7.3-IOS), by semantic role, each
/// mapped to a MsgrDesign token. Views read colors, faces and sizes ONLY through here. No literal color or size is
/// spelled here.
///
/// There is no artboard for this screen yet, so it reuses the Privacy screen's header and 52 pt rows, the Username
/// screen's 48 pt primary button and the Safety number scanner's viewfinder; every control clears 44 pt.
enum LinkedDevicesStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let minHitTarget = MsgrMetric.minHitTarget
    static let sectionGap = MsgrMetric.sectionSpacing

    // MARK: Header (shared with Privacy)

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerInset = MsgrMetric.navHeaderInset
    static let headerGap = MsgrMetric.navHeaderGap
    static let headerForeground = MsgrColor.text
    static let backIconSize = MsgrMetric.iconSize
    static let titleFace = MsgrFont.displayBold
    static let titleSize = MsgrMetric.navTitleSize
    static let titleTracking = MsgrMetric.navTitleTracking
    static let countFace = MsgrFont.bodyRegular
    static let countSize = MsgrMetric.bodySize
    static let countForeground = MsgrColor.muted

    // MARK: Rows

    static let rowHeight = MsgrMetric.settingsRowHeight
    static let rowGap = MsgrMetric.hairline * 2
    static let nameFace = MsgrFont.bodyMedium
    static let nameSize = MsgrMetric.bodySize
    static let nameForeground = MsgrColor.text
    static let detailFace = MsgrFont.bodyRegular
    static let detailSize = MsgrMetric.captionSize
    static let detailForeground = MsgrColor.muted
    static let rowBackground = MsgrColor.background
    /// The swipe action's destructive fill: the shared warn fade (MSGR-27.8-IOS).
    static let unlinkTint = MsgrColor.warnFade
    /// The swipe action's Unlink label on `unlinkTint` (MSGR-27.1-IOS).
    static let unlinkText = MsgrColor.onWarn
    static let unlinkFace = MsgrFont.bodySemiBold
    static let unlinkSize = MsgrMetric.bodySize
    static let emptyForeground = MsgrColor.muted
    static let emptyFace = MsgrFont.bodyRegular
    static let emptySize = MsgrMetric.bodySize

    // MARK: Progress and retry

    static let progressTint = MsgrColor.accent
    static let progressForeground = MsgrColor.muted
    static let progressFace = MsgrFont.bodyRegular
    static let progressSize = MsgrMetric.captionSize
    /// MSGR-27.12-IOS: Try again is a secondary button on the shared neutral fade (flat `surface` while disabled).
    static let retryFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let retryText = MsgrColor.text

    // MARK: Link new device

    static let buttonHeight = MsgrMetric.usernameFooterButtonHeight
    static let buttonCornerRadius = MsgrMetric.usernameFooterButtonCornerRadius
    static let buttonFace = MsgrFont.bodySemiBold
    static let buttonSize = MsgrMetric.bodySize
    /// MSGR-27.7-IOS: Link new device is filled with the shared accent fade.
    static let buttonFill = MsgrColor.accentFade
    static let buttonText = MsgrColor.onAccent
    static let disabledFill = MsgrColor.surface2
    static let disabledText = MsgrColor.muted

    /// Link new device's fill for its enabled state.
    static func buttonBackground(isEnabled: Bool) -> AnyShapeStyle {
        isEnabled ? AnyShapeStyle(buttonFill) : AnyShapeStyle(disabledFill)
    }

    // MARK: Notices

    static let noticeFace = MsgrFont.bodyRegular
    static let noticeSize = MsgrMetric.captionSize
    static let failureForeground = MsgrColor.warn
    static let successForeground = MsgrColor.accent

    // MARK: Scanner

    static let viewfinderSize = MsgrMetric.scannerViewfinderSize
    static let viewfinderBorder = MsgrColor.accent
    static let viewfinderLineWidth = MsgrMetric.hairline * 2
    static let viewfinderCornerRadius = MsgrMetric.usernameFooterButtonCornerRadius
    /// MSGR-27.12-IOS: the scanner's Cancel on the shared neutral fade (flat `surface` while disabled).
    static let cancelFill = MsgrNeutralFill(disabled: MsgrColor.surface)
    static let cancelText = MsgrColor.text

    /// A face from this style at its design size, Dynamic Type scaled.
    static func font(_ face: String, _ size: CGFloat) -> Font {
        MsgrFont.scaled(face, size: size)
    }
}
