import MsgrDesign
import MsgrStorage
import SwiftUI

/// The inspector's action row, cards, members and Leave group (MSGR-32.5-IOS), kept out of the struct body for its
/// length limit. Every value comes from `ConversationInspectorStyle`.
extension GroupInfoInspectorView {
    // MARK: Actions

    var actionRow: some View {
        HStack(spacing: ConversationInspectorStyle.actionGap) {
            ForEach(GroupInfoPresenter.inspectorActions, id: \.identifier) { action in
                actionTile(action)
            }
        }
    }

    private func actionTile(_ action: GroupAction) -> some View {
        let isMute = action.identifier == "group-inspector-action-mute"
        let muted = isMute && model.isMuted
        let label = isMute ? model.muteLabel : action.label
        let fill: any ShapeStyle = isMute
            ? ConversationInspectorStyle.muteFill(isMuted: model.isMuted) : ConversationInspectorStyle.actionFill
        return Button { perform(action.identifier) } label: {
            VStack(spacing: ConversationInspectorStyle.actionInnerGap) {
                Image(systemName: action.symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(
                        width: ConversationInspectorStyle.actionIconSize,
                        height: ConversationInspectorStyle.actionIconSize
                    )
                Text(label)
                    .font(ConversationInspectorStyle.captionFont)
            }
            .foregroundStyle(
                isMute ? ConversationInspectorStyle.muteInk(isMuted: model.isMuted) : ConversationInspectorStyle.ink
            )
            .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.actionHeight)
            .msgrPressFill(fill, in: ConversationInspectorStyle.actionShape)
            .contentShape(ConversationInspectorStyle.actionShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        // Audio and Video wait for group calls (MSGR-10.4-XREPO), as the compact screen's Call does.
        .disabled(!action.isEnabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(muted ? .isSelected : [])
        .accessibilityIdentifier(action.identifier)
        .msgrTestAction(action.identifier) { perform(action.identifier) }
        .msgrTestFrame(action.identifier)
        .msgrTestValue(action.identifier, label)
    }

    private func perform(_ identifier: String) {
        switch identifier {
        case "group-inspector-action-mute": model.toggleMute()
        case "group-inspector-action-search": model.showSearch()
        default: break
        }
    }

    // MARK: Cards

    func linkAndTimerCard(_ info: GroupInfo) -> some View {
        VStack(spacing: 0) {
            InspectorValueRow(
                symbol: "timer",
                title: GroupInfoPresenter.disappearingTitle,
                value: model.timerValue,
                identifier: "group-inspector-disappearing",
                showsDivider: true,
                action: info.canEditInfo ? { timer = model.makeTimerModel() } : nil
            )
            InspectorValueRow(
                symbol: "link",
                title: GroupInfoPresenter.groupLinkTitle,
                value: GroupInfoPresenter.inspectorLinkValue(info),
                identifier: "group-inspector-link",
                showsDivider: false,
                action: { model.isShowingInviteLink = true }
            )
        }
        .background(ConversationInspectorStyle.cardFill, in: ConversationInspectorStyle.cardShape)
        // DEBUG probe (MSGR-32.5-IOS): the two values the card draws.
        .msgrTestValue("group-inspector-card", "\(model.timerValue)|\(GroupInfoPresenter.inspectorLinkValue(info))")
    }

    func membersHeader(_ info: GroupInfo) -> some View {
        HStack(alignment: .center) {
            Text(GroupInfoPresenter.membersHeader(count: info.memberCount))
                .font(ConversationInspectorStyle.membersHeaderFont)
                .foregroundStyle(ConversationInspectorStyle.mutedInk)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("group-inspector-members-title")
            Spacer(minLength: 0)
            Button(action: onSeeAll) {
                Text(GroupInfoPresenter.seeAll)
                    .font(ConversationInspectorStyle.membersHeaderFont)
                    .foregroundStyle(ConversationInspectorStyle.ink)
                    .frame(minWidth: MsgrMetric.minHitTarget, minHeight: ConversationInspectorStyle.seeAllMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityIdentifier("group-inspector-see-all")
        }
        .padding(.horizontal, ConversationInspectorStyle.membersHeaderPadding)
    }

    func membersCard(_ info: GroupInfo) -> some View {
        let preview = GroupInfoPresenter.previewMembers(info.members)
        return VStack(spacing: 0) {
            if info.canAddMembers {
                Button { addMembers = model.makeAddMembersModel() } label: {
                    HStack(spacing: ConversationInspectorStyle.rowGap) {
                        InspectorAddTile()
                        Text(GroupInfoPresenter.addMembers)
                            .font(ConversationInspectorStyle.rowStrongFont)
                            .foregroundStyle(ConversationInspectorStyle.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, ConversationInspectorStyle.rowPadding)
                    .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.memberRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(GroupInfoPresenter.addMembers)
                .accessibilityIdentifier("group-inspector-add-members")
            }
            ForEach(Array(preview.enumerated()), id: \.element.id) { index, member in
                memberRow(member, showsTopBorder: index > 0 || info.canAddMembers)
            }
        }
        .background(ConversationInspectorStyle.cardFill, in: ConversationInspectorStyle.cardShape)
        .clipShape(ConversationInspectorStyle.cardShape)
        // DEBUG probe (MSGR-32.5-IOS): the member ids previewed, in order.
        .msgrTestValue("group-inspector-members", preview.map(\.id).joined(separator: ","))
    }

    private func memberRow(_ member: GroupInfoMember, showsTopBorder: Bool) -> some View {
        HStack(spacing: ConversationInspectorStyle.rowGap) {
            GroupMemberAvatar(
                member: member,
                size: ConversationInspectorStyle.memberAvatarSize,
                cornerRadius: ConversationInspectorStyle.memberAvatarRadius,
                initialsFont: ConversationInspectorStyle.memberInitialsFont
            )
            .msgrTestFrame("group-inspector-member-avatar-\(member.id)")
            Text(member.isSelf ? GroupInfoPresenter.you : member.name)
                .font(ConversationInspectorStyle.rowFont)
                .foregroundStyle(ConversationInspectorStyle.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(GroupInfoPresenter.inspectorRole(member))
                .font(ConversationInspectorStyle.captionFont)
                .foregroundStyle(ConversationInspectorStyle.mutedInk)
        }
        .padding(.horizontal, ConversationInspectorStyle.rowPadding)
        .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.memberRowHeight)
        .overlay(alignment: .top) {
            if showsTopBorder {
                ConversationInspectorStyle.dividerFill
                    .frame(height: ConversationInspectorStyle.dividerHeight)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(GroupInfoPresenter.accessibilityLabel(member))
        .accessibilityIdentifier("group-inspector-member-\(member.id)")
    }

    // MARK: Leave group

    var leaveButton: some View {
        Button { model.isConfirmingLeave = true } label: {
            Text(GroupInfoPresenter.leave)
                .font(ConversationInspectorStyle.rowStrongFont)
                .foregroundStyle(ConversationInspectorStyle.leaveInk)
                .frame(maxWidth: .infinity, minHeight: ConversationInspectorStyle.leaveHeight)
                .msgrPressFill(ConversationInspectorStyle.leaveFill, in: ConversationInspectorStyle.leaveShape)
                .contentShape(ConversationInspectorStyle.leaveShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(model.isDisbanding)
        .accessibilityIdentifier("group-inspector-leave")
        .msgrTestFrame("group-inspector-leave")
    }
}
