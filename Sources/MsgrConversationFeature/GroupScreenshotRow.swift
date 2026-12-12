import MsgrDesign
import SwiftUI

/// The Permissions card's "Require screenshot blocking" switch (MSGR-33.10-IOS), under the four permission rows.
/// Enabled for an active admin; a member sees it disabled with the footnote "Only admins can change this". Every
/// value comes from `GroupInfoStyle` and `GroupInfoPresenter`; the switch row is at least 44 pt.
struct GroupScreenshotRow: View {
    let model: GroupInfoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(GroupInfoStyle.rowDivider)
                .frame(height: GroupInfoStyle.rowDividerHeight)
            Toggle(GroupInfoPresenter.screenshotToggleTitle, isOn: Binding(
                get: { model.screenshotToggleOn },
                set: { model.setBlockScreenshotters($0) }
            ))
            .toggleStyle(GroupInfoStyle.switchStyle)
            .font(GroupInfoStyle.bodyFont)
            .foregroundStyle(GroupInfoStyle.rowLabelColor(isDisabled: !model.canChangeScreenshotRequirement))
            .disabled(!model.canChangeScreenshotRequirement)
            .padding(.horizontal, GroupInfoStyle.rowPadding)
            .frame(minHeight: max(GroupInfoStyle.permissionRowHeight, GroupInfoStyle.minHitTarget))
            .accessibilityIdentifier(GroupInfoPresenter.screenshotToggleIdentifier)
            if !model.canChangeScreenshotRequirement {
                Text(GroupInfoPresenter.adminOnlyChangeText)
                    .font(GroupInfoStyle.captionFont)
                    .foregroundStyle(GroupInfoStyle.rowValue)
                    .padding(.horizontal, GroupInfoStyle.rowPadding)
                    .padding(.bottom, GroupInfoStyle.rowGap)
                    .accessibilityIdentifier(GroupInfoPresenter.screenshotFootnoteIdentifier)
            }
        }
    }
}
