import MsgrDesign
import SwiftUI

/// The pushed Settings screens' shared header (MSGR-2.9-IOS Profile and Notifications, laid out like Privacy's): a 44
/// pt
/// Back chevron and the screen title. Every value comes from `PrivacySettingsStyle`.
struct SettingsScreenHeader: View {
    let title: String
    let identifier: String
    let onBack: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: PrivacySettingsStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: PrivacySettingsStyle.backIconSize, height: PrivacySettingsStyle.backIconSize)
                    .foregroundStyle(PrivacySettingsStyle.headerForeground)
                    .frame(width: PrivacySettingsStyle.minHitTarget, height: PrivacySettingsStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel("Back to settings")
            .accessibilityIdentifier("\(identifier)-back")
            Text(title)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.titleFace, PrivacySettingsStyle.titleSize))
                .tracking(PrivacySettingsStyle.titleTracking)
                .foregroundStyle(PrivacySettingsStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-\(identifier)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PrivacySettingsStyle.headerInset)
        .frame(minHeight: PrivacySettingsStyle.headerHeight)
    }
}

/// A full-width capsule button, at least 44 pt tall, accent when enabled.
struct SettingsPrimaryButton: View {
    let title: String
    let isEnabled: Bool
    let identifier: String
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.primaryButtonFace, PrivacySettingsStyle.labelSize))
                .foregroundStyle(isEnabled ? PrivacySettingsStyle.primaryButtonText
                    : PrivacySettingsStyle.disabledButtonText)
                .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.minHitTarget)
                .msgrPressFill(
                    PrivacySettingsStyle.primaryButtonBackground(isEnabled: isEnabled),
                    in: Capsule()
                )
                .contentShape(Capsule())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!isEnabled)
        .accessibilityIdentifier(identifier)
    }
}

/// A body-text paragraph in the muted (or failure) color.
struct SettingsMessage: View {
    let text: String
    var isFailure = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(text)
            .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
            .foregroundStyle(isFailure ? PrivacySettingsStyle.failureForeground
                : PrivacySettingsStyle.sheetMessageForeground)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
