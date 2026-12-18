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

/// A member's initials tile ("You" for this account), hidden from VoiceOver (the row reads it). The ONE tile both
/// surfaces draw (MSGR-11.258-IOS): the pushed screen's 40 pt and the iPad inspector's 36 pt differ only in the size,
/// radius and font their style passes — none has a default, so a caller cannot fall back to the other's.
struct GroupMemberAvatar: View {
    let member: GroupInfoMember
    let size: CGFloat
    let cornerRadius: CGFloat
    let initialsFont: Font

    var body: some View {
        let tint = GroupInfoStyle.tint(index: GroupInfoPresenter.tintIndex(member))
        Text(GroupInfoPresenter.avatarText(member))
            .font(initialsFont)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(tint.foreground)
            .frame(width: size, height: size)
            .background(tint.background, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
            // MSGR-33.7-IOS: applied OUTSIDE the tile's own hidden modifier, so the dot stays its own element
            // ("group-member-screenshot-dot-<id>", "Allows screenshots") in the pushed list and the inspector.
            .msgrScreenshotWarningDot(
                member.screenshotsAllowed,
                avatarSize: size,
                identifier: "group-member-screenshot-dot-\(member.id)"
            )
    }
}

extension GroupMemberAvatar {
    /// The pushed Group info screen's 40 pt tile (Members and Requests rows), measured by the DEBUG probe.
    static func pushed(_ member: GroupInfoMember) -> some View {
        GroupMemberAvatar(
            member: member,
            size: GroupInfoStyle.memberAvatarSize,
            cornerRadius: GroupInfoStyle.memberAvatarCornerRadius,
            initialsFont: GroupInfoStyle.memberAvatarFont
        )
        .msgrTestFrame("group-member-avatar-\(member.id)")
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
                    GroupMemberAvatar.pushed(member)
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
                    GroupMemberAvatar.pushed(member)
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
