import MsgrDesign
import SwiftUI

/// A Group info section header (`h2`: 28 pt, Hanken 600 13 pt, uppercase, tracked, muted).
struct GroupSectionHeader: View {
    let title: String
    let identifier: String

    var body: some View {
        Text(title.uppercased())
            .font(GroupInfoStyle.sectionFont)
            .tracking(GroupInfoStyle.sectionHeaderTracking)
            .foregroundStyle(GroupInfoStyle.sectionHeader)
            .frame(minHeight: GroupInfoStyle.sectionHeaderHeight, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }
}

/// One card row: an optional accent glyph, the title, the muted value, a 1 pt divider under it. With an `action` it is
/// a button (an admin's permission picker, the invite link sheet, the timer screen); without one a plain element.
/// Either
/// way VoiceOver and UI tests read the title as its label and the value as its value.
struct GroupValueRow: View {
    let title: String
    let value: String
    let identifier: String
    let height: CGFloat
    let showsDivider: Bool
    var symbol: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
        }
    }

    private var content: some View {
        HStack(spacing: GroupInfoStyle.rowGap) {
            if let symbol {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: GroupInfoStyle.iconSize, height: GroupInfoStyle.iconSize)
                    .foregroundStyle(GroupInfoStyle.rowIcon)
            }
            Text(title)
                .font(GroupInfoStyle.bodyFont)
                .foregroundStyle(GroupInfoStyle.rowLabel)
            Spacer(minLength: GroupInfoStyle.rowGap)
            Text(value)
                .font(GroupInfoStyle.bodyFont)
                .foregroundStyle(GroupInfoStyle.rowValue)
        }
        .padding(.horizontal, GroupInfoStyle.rowPadding)
        .frame(maxWidth: .infinity, minHeight: max(height, GroupInfoStyle.minHitTarget))
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(GroupInfoStyle.rowDivider)
                    .frame(height: GroupInfoStyle.rowDividerHeight)
            }
        }
        .contentShape(Rectangle())
    }
}

/// A member's 40 pt initials tile ("You" on lime-on-moss for this account). MSGR-33.7-IOS: a member whose primary
/// device allows screenshots carries the warning dot, `group-member-<id>-screenshot-warning`, applied AFTER the
/// tile's `accessibilityHidden` so it stays an element inside the row's `.contain` group.
struct GroupMemberAvatar: View {
    let member: GroupInfoMember

    var body: some View {
        let tint = GroupInfoStyle.tint(index: GroupInfoPresenter.tintIndex(member))
        Text(GroupInfoPresenter.avatarText(member))
            .font(GroupInfoStyle.memberAvatarFont)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(tint.foreground)
            .frame(width: GroupInfoStyle.memberAvatarSize, height: GroupInfoStyle.memberAvatarSize)
            .background(
                tint.background,
                in: RoundedRectangle(cornerRadius: GroupInfoStyle.memberAvatarCornerRadius, style: .continuous)
            )
            .accessibilityHidden(true)
            .msgrScreenshotWarning(
                member.allowsScreenshots,
                avatarSize: GroupInfoStyle.memberAvatarSize,
                identifierPrefix: "group-member-\(member.id)"
            )
    }
}

/// The Members section: a 56 pt row per member (tile, name, role line, Admin badge), this account first. Its header
/// carries the at least 44 pt Add members button (MSGR-6.5-IOS) only when `onAddMembers` is set — the caller sets it
/// only while `GroupInfo.canAddMembers`.
struct GroupMembersSection: View {
    let members: [GroupInfoMember]
    var onAddMembers: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: GroupInfoStyle.rowGap) {
                GroupSectionHeader(title: GroupInfoPresenter.membersTitle, identifier: "group-members-title")
                Spacer(minLength: 0)
                if let onAddMembers {
                    Button(action: onAddMembers) {
                        Label(GroupInfoPresenter.addMembers, systemImage: "person.badge.plus")
                            .font(GroupInfoStyle.strongFont)
                            .foregroundStyle(GroupInfoStyle.editForeground)
                            .frame(minWidth: GroupInfoStyle.minHitTarget, minHeight: GroupInfoStyle.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MsgrPressStyle())
                    .accessibilityLabel(GroupInfoPresenter.addMembers)
                    .accessibilityIdentifier("group-add-members")
                }
            }
            ForEach(members) { member in
                HStack(spacing: GroupInfoStyle.rowGap) {
                    GroupMemberAvatar(member: member)
                    VStack(alignment: .leading, spacing: GroupInfoStyle.memberLineGap) {
                        Text(member.name)
                            .font(GroupInfoStyle.strongFont)
                            .foregroundStyle(GroupInfoStyle.memberName)
                            .accessibilityIdentifier("group-member-name-\(member.id)")
                        if let label = member.label {
                            Text(label)
                                .font(GroupInfoStyle.captionFont)
                                .foregroundStyle(GroupInfoStyle.memberRole)
                                .accessibilityIdentifier("group-member-role-\(member.id)")
                        }
                    }
                    Spacer(minLength: 0)
                    if member.isAdmin {
                        Text(GroupInfoPresenter.adminBadge)
                            .font(GroupInfoStyle.captionFont)
                            .foregroundStyle(GroupInfoStyle.badge)
                            .padding(.horizontal, GroupInfoStyle.badgePadding)
                            .frame(height: GroupInfoStyle.badgeHeight)
                            .overlay(
                                RoundedRectangle(cornerRadius: GroupInfoStyle.badgeCornerRadius, style: .continuous)
                                    .strokeBorder(GroupInfoStyle.badge, lineWidth: GroupInfoStyle.badgeBorder)
                            )
                            .accessibilityIdentifier("group-member-admin-\(member.id)")
                    }
                }
                .frame(minHeight: GroupInfoStyle.memberRowHeight)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(GroupInfoPresenter.accessibilityLabel(member))
                .accessibilityIdentifier("group-member-\(member.id)")
            }
        }
        .padding(.horizontal, GroupInfoStyle.screenPadding)
    }
}

/// The admins' Requests section: a row per pending joiner with Approve and Reject (each at least 44 pt).
struct GroupRequestsSection: View {
    let model: GroupInfoModel
    let requests: [GroupInfoMember]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupSectionHeader(title: GroupInfoPresenter.requestsTitle, identifier: "group-requests-title")
            ForEach(requests) { member in
                HStack(spacing: GroupInfoStyle.rowGap) {
                    GroupMemberAvatar(member: member)
                    Text(member.name)
                        .font(GroupInfoStyle.strongFont)
                        .foregroundStyle(GroupInfoStyle.memberName)
                    Spacer(minLength: 0)
                    Button { model.reject(member) } label: {
                        Text(GroupInfoPresenter.reject)
                            .frame(minWidth: GroupInfoStyle.minHitTarget, minHeight: GroupInfoStyle.minHitTarget)
                    }
                    .foregroundStyle(GroupInfoStyle.reject)
                    .accessibilityIdentifier("group-request-reject-\(member.id)")
                    Button { model.approve(member) } label: {
                        Text(GroupInfoPresenter.approve)
                            .frame(minWidth: GroupInfoStyle.minHitTarget, minHeight: GroupInfoStyle.minHitTarget)
                    }
                    .foregroundStyle(GroupInfoStyle.approve)
                    .accessibilityIdentifier("group-request-approve-\(member.id)")
                }
                .buttonStyle(MsgrPressStyle())
                .font(GroupInfoStyle.strongFont)
                .frame(minHeight: GroupInfoStyle.memberRowHeight)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("group-request-\(member.id)")
            }
        }
        .padding(.horizontal, GroupInfoStyle.screenPadding)
    }
}
