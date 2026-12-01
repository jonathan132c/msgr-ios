import MsgrDesign
import SwiftUI

/// The confirmation sheet over a scrim: "Add Mara and Jonas to Tenants Union?", "Everyone in the group will see that
/// you added them.", Add to group and Cancel. A scrim tap and VoiceOver's escape gesture are Cancel; nothing is sent
/// until Add to group.
struct AddMembersConfirmSheet: View {
    let model: AddMembersModel

    var body: some View {
        ZStack(alignment: .bottom) {
            Button {
                model.cancelConfirm()
            } label: {
                MsgrColor.transparent
                    .msgrPressFill(AddMembersStyle.scrim, in: Rectangle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .ignoresSafeArea()
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AddMembersStyle.sheetGap) {
                Text(model.confirmTitle)
                    .font(AddMembersStyle.sheetTitleFont)
                    .foregroundStyle(AddMembersStyle.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("add-members-confirm-title")
                Text(AddMembersPresenter.confirmBody)
                    .font(AddMembersStyle.bodyFont)
                    .foregroundStyle(AddMembersStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-members-confirm-body")
                AddMembersButton(
                    title: AddMembersPresenter.confirmAdd,
                    kind: .primary,
                    identifier: "add-members-confirm-add"
                ) { model.confirm() }
                AddMembersButton(
                    title: AddMembersPresenter.cancel,
                    kind: .secondary,
                    identifier: "add-members-confirm-cancel"
                ) { model.cancelConfirm() }
            }
            .padding(.top, AddMembersStyle.sheetTopPadding)
            .padding(.bottom, AddMembersStyle.sheetBottomPadding)
            .padding(.horizontal, AddMembersStyle.screenPadding)
            .frame(maxWidth: .infinity)
            .background(
                AddMembersStyle.sheetFill,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: AddMembersStyle.sheetCornerRadius,
                    topTrailingRadius: AddMembersStyle.sheetCornerRadius,
                    style: .continuous
                )
            )
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { model.cancelConfirm() }
            .accessibilityIdentifier("add-members-confirm")
        }
    }
}

/// The done state over the whole screen: the tick, "2 people added", `The group now shows "You added Mara and Jonas".`,
/// Back to group and Add more people.
struct AddMembersDoneView: View {
    let model: AddMembersModel
    let names: [String]
    let onBack: @MainActor () -> Void

    var body: some View {
        VStack(spacing: AddMembersStyle.doneGap) {
            VStack(spacing: AddMembersStyle.doneInnerGap) {
                Image(systemName: "checkmark")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.bold)
                    .frame(width: AddMembersStyle.doneCheckSize, height: AddMembersStyle.doneCheckSize)
                    .foregroundStyle(AddMembersStyle.doneIcon)
                    .frame(width: AddMembersStyle.doneIconSize, height: AddMembersStyle.doneIconSize)
                    .background(
                        AddMembersStyle.doneIconFill,
                        in: RoundedRectangle(cornerRadius: AddMembersStyle.doneIconCornerRadius, style: .continuous)
                    )
                    .accessibilityHidden(true)
                Text(AddMembersPresenter.doneTitle(count: names.count))
                    .font(AddMembersStyle.doneTitleFont)
                    .foregroundStyle(AddMembersStyle.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("add-members-done-title")
                Text(AddMembersPresenter.doneBody(names: names))
                    .font(AddMembersStyle.bodyFont)
                    .foregroundStyle(AddMembersStyle.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: AddMembersStyle.doneTextMaxWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-members-done-body")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            AddMembersButton(
                title: AddMembersPresenter.backToGroup,
                kind: .primary,
                identifier: "add-members-done-back"
            ) { onBack() }
            AddMembersButton(
                title: AddMembersPresenter.addMore,
                kind: .quiet,
                height: AddMembersStyle.secondaryButtonHeight,
                identifier: "add-members-done-more"
            ) { model.addMore() }
        }
        .padding(.top, AddMembersStyle.doneTopPadding)
        .padding(.bottom, AddMembersStyle.footerBottomPadding)
        .padding(.horizontal, AddMembersStyle.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AddMembersStyle.screenBackground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("add-members-done")
    }
}
