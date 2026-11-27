import MsgrDesign
import SwiftUI

/// Every visual value the Privacy screen draws with, by semantic role, each mapped to a MsgrDesign token
/// (design/msgr/Privacy.dc.html). Views read colors, faces and sizes ONLY through here, so a design-system swap is a
/// change to this one file (or to Tokens.swift). No literal color or size is spelled here.
///
/// Deliberate deviation, following the design of record over the ticket's prose: rows are the artboard's 52 pt
/// (`settingsRowHeight`), not 48 — both clear the 44 pt minimum the acceptance criterion pins.
enum PrivacySettingsStyle {
    // MARK: Screen

    static let screenBackground = MsgrColor.background
    static let screenPadding = MsgrMetric.screenPadding
    static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header

    static let headerHeight = MsgrMetric.navHeaderHeight
    static let headerInset = MsgrMetric.navHeaderInset
    static let headerGap = MsgrMetric.navHeaderGap
    static let headerForeground = MsgrColor.text
    static let backIconSize = MsgrMetric.iconSize
    static let titleFace = MsgrFont.displayBold
    static let titleSize = MsgrMetric.navTitleSize
    static let titleTracking = MsgrMetric.navTitleTracking

    // MARK: Section headers

    static let sectionHeaderHeight = MsgrMetric.settingsSectionHeaderHeight
    static let sectionHeaderFace = MsgrFont.bodySemiBold
    static let sectionHeaderSize = MsgrMetric.settingsSectionHeaderSize
    static let sectionHeaderTracking = MsgrMetric.settingsSectionHeaderTracking
    static let sectionHeaderForeground = MsgrColor.muted

    // MARK: Rows

    static let rowHeight = MsgrMetric.settingsRowHeight
    static let rowGap = MsgrMetric.settingsRowGap
    static let labelFace = MsgrFont.bodyRegular
    static let labelSize = MsgrMetric.bodySize
    static let labelForeground = MsgrColor.text
    static let valueFace = MsgrFont.bodyRegular
    static let valueSize = MsgrMetric.bodySize
    static let valueForeground = MsgrColor.muted
    static let usernameFace = MsgrFont.monoMedium
    static let usernameSize = MsgrMetric.settingsValueMonoSize
    static let usernameForeground = MsgrColor.accent
    static let valueGap = MsgrMetric.settingsValueGap
    static let chevronSize = MsgrMetric.settingsChevronSize
    static let chevronForeground = MsgrColor.muted

    // MARK: Row footer (MSGR-20.5-IOS: In-app sounds; MSGR-23.3-IOS: Stories' "Share and view stories")

    static let footerFace = MsgrFont.bodyRegular
    static let footerSize = MsgrMetric.captionSize
    static let footerForeground = MsgrColor.muted
    /// Space under the footer, so it reads as the row's and not the next section header's.
    static let footerBottomPadding = MsgrMetric.settingsRowGap

    // MARK: Switch

    static let switchTrackWidth = MsgrMetric.switchTrackWidth
    static let switchTrackHeight = MsgrMetric.switchTrackHeight
    static let switchTrackPadding = MsgrMetric.switchTrackPadding
    static let switchKnobSize = MsgrMetric.switchKnobSize
    /// MSGR-27.7-IOS: the on track is filled with the shared accent fade.
    static let switchOnTrack = MsgrColor.accentFade
    static let switchOnKnob = MsgrColor.onAccent
    static let switchOffTrack = MsgrColor.border
    static let switchOffKnob = MsgrColor.muted
    /// The knob's slide between leading and trailing.
    static let switchAnimation = Animation.easeOut(duration: 0.15)

    // MARK: Failure line and PIN sheet

    static let failureForeground = MsgrColor.warn
    static let sheetBackground = MsgrColor.background
    static let fieldBackground = MsgrColor.surface
    static let fieldBorder = MsgrColor.border
    static let fieldFace = MsgrFont.monoMedium
    static let fieldForeground = MsgrColor.text
    static let sheetTitleFace = MsgrFont.displayBold
    static let sheetMessageForeground = MsgrColor.muted
    static let primaryButtonFace = MsgrFont.bodySemiBold
    /// MSGR-27.7-IOS: the enabled primary button is filled with the shared accent fade.
    static let primaryButtonFill = MsgrColor.accentFade
    static let primaryButtonText = MsgrColor.onAccent
    static let disabledButtonFill = MsgrColor.surface2
    static let disabledButtonText = MsgrColor.muted
    static let secondaryButtonFace = MsgrFont.bodyMedium
    static let secondaryButtonText = MsgrColor.accent

    /// The primary button's fill for its enabled state.
    static func primaryButtonBackground(isEnabled: Bool) -> AnyShapeStyle {
        isEnabled ? AnyShapeStyle(primaryButtonFill) : AnyShapeStyle(disabledButtonFill)
    }

    /// The switch track's fill for its state.
    static func switchTrack(isOn: Bool) -> AnyShapeStyle {
        isOn ? AnyShapeStyle(switchOnTrack) : AnyShapeStyle(switchOffTrack)
    }

    /// A face from this style at its design size, Dynamic Type scaled.
    static func font(_ face: String, _ size: CGFloat) -> Font {
        MsgrFont.scaled(face, size: size)
    }
}
