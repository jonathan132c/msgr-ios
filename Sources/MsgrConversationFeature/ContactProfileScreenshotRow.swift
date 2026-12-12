import MsgrDesign
import SwiftUI

extension ContactProfileStyle {
    /// MSGR-33.10-IOS: the Require screenshot blocking switch is the shared accent-fade switch.
    static let screenshotSwitchStyle = MsgrAccentSwitchStyle()
}

/// The settings card's "Require screenshot blocking" row (MSGR-33.10-IOS), below Disappearing messages: a switch (at
/// least 44 pt) and, under it, the footnote "People whose device allows screenshots can't open this chat until they
/// turn on Block screenshots." Disabled — like the Disappearing messages row — in a pending request or a blocked chat.
struct ContactProfileScreenshotRow: View {
    let model: ContactProfileModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(ContactProfilePresenter.screenshotRequirementTitle, isOn: Binding(
                get: { model.screenshotToggleOn },
                set: { model.setScreenshotRequirement($0) }
            ))
            .toggleStyle(ContactProfileStyle.screenshotSwitchStyle)
            .font(ContactProfileStyle.bodyFont)
            .foregroundStyle(ContactProfileStyle.rowLabelColor(isDisabled: !model.canChangeScreenshotRequirement))
            .disabled(!model.canChangeScreenshotRequirement)
            .padding(.horizontal, ContactProfileStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: max(ContactProfileStyle.rowHeight, ContactProfileStyle.minHitTarget))
            .accessibilityIdentifier(ContactProfilePresenter.screenshotRequirementIdentifier)
            Text(model.screenshotFailed
                ? ContactProfilePresenter.screenshotRequirementFailedText
                : ContactProfilePresenter.screenshotRequirementFootnote)
                .font(ContactProfileStyle.captionFont)
                .foregroundStyle(model.screenshotFailed ? ContactProfileStyle.failure : ContactProfileStyle.rowValue)
                .padding(.horizontal, ContactProfileStyle.rowPadding)
                .padding(.bottom, ContactProfileStyle.rowGap)
                .accessibilityIdentifier(ContactProfilePresenter.screenshotRequirementFootnoteIdentifier)
            Rectangle()
                .fill(ContactProfileStyle.rowDivider)
                .frame(height: ContactProfileStyle.rowDividerHeight)
        }
    }
}
