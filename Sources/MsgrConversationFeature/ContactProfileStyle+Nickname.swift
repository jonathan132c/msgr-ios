import MsgrDesign
import SwiftUI

/// Every visual value of the Nickname row and the nickname sheet (MSGR-18.5-IOS), mapped to MsgrDesign tokens only, so
/// a design-system swap is a change here or in Tokens.swift / ContactProfileMetrics.swift. `ContactProfileStyleTests`
/// pins the values.
public extension ContactProfileStyle {
    // MARK: Nickname row

    static let nicknameIcon = MsgrColor.muted
    static let nicknameIconSize = MsgrMetric.contactProfileNicknameIconSize
    static let nicknameLineGap = MsgrMetric.contactProfileNicknameLineGap
    /// The hero's "Nickname · profile name …" line under the title.
    static let nicknameSubtitle = MsgrColor.muted

    // MARK: Sheet

    static let sheetBackground = MsgrColor.surface
    static let sheetPadding = MsgrMetric.screenPadding
    static let sheetGap = MsgrMetric.contactProfileNicknameSheetGap
    static let sheetTitle = MsgrColor.text
    static let sheetCopy = MsgrColor.muted
    static let fieldLabel = MsgrColor.muted
    static let fieldFill = MsgrColor.background
    static let fieldText = MsgrColor.text
    static let fieldHeight = MsgrMetric.contactProfileNicknameFieldHeight
    /// The field's border: the accent while focused, the rest border otherwise.
    static let fieldFocusBorder = MsgrColor.accent
    static let fieldRestBorder = MsgrColor.border
    static let fieldFocusBorderWidth = MsgrMetric.contactProfileNicknameFocusBorder
    static let fieldRestBorderWidth = MsgrMetric.contactProfileNicknameRestBorder
    static let counter = MsgrColor.muted
    static let previewFill = MsgrColor.background
    static let previewTitle = MsgrColor.muted
    static let previewName = MsgrColor.text
    static let previewAvatarSize = MsgrMetric.contactProfileNicknamePreviewAvatarSize
    static let previewAvatarRadius = MsgrMetric.contactProfileNicknamePreviewRadius
    static let previewAvatarTextSize = MsgrMetric.contactProfileNicknamePreviewTextSize
    static let previewNameSize = MsgrMetric.contactProfileNicknamePreviewNameSize
    /// Save nickname while enabled: the shared accent fade (MSGR-27.7-IOS).
    static let primaryFill = MsgrColor.accentFade
    static let primaryForeground = MsgrColor.onAccent
    /// Save nickname while disabled (trimmed field empty or unchanged).
    static let primaryDisabledFill = MsgrColor.surface2
    static let primaryDisabledForeground = MsgrColor.muted
    static let buttonHeight = MsgrMetric.contactProfileNicknameButtonHeight
    static let cancelForeground = MsgrColor.text
    /// Remove nickname: the warning colour.
    static let removeForeground = MsgrColor.warn

    /// The field's border colour for its focus state.
    static func fieldBorder(isFocused: Bool) -> Color {
        isFocused ? fieldFocusBorder : fieldRestBorder
    }

    /// The field's border width for its focus state.
    static func fieldBorderWidth(isFocused: Bool) -> CGFloat {
        isFocused ? fieldFocusBorderWidth : fieldRestBorderWidth
    }

    /// Save nickname's fill / text for its enabled state.
    static func primaryColors(isEnabled: Bool) -> (fill: AnyShapeStyle, foreground: Color) {
        isEnabled
            ? (AnyShapeStyle(primaryFill), primaryForeground)
            : (AnyShapeStyle(primaryDisabledFill), primaryDisabledForeground)
    }

    // MARK: Type

    internal static var sheetTitleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: nameSize)
    }

    internal static var fieldLabelFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: actionLabelSize)
    }

    internal static var previewAvatarFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: previewAvatarTextSize)
    }

    internal static var previewNameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: previewNameSize)
    }
}
