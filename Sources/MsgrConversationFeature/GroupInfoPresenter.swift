import Foundation
import MsgrCore
import MsgrDesign
import MsgrStorage

/// One permission row as drawn: its title, its value ("Admins only" / "All members") and its identifiers.
public struct GroupPermissionRow: Equatable, Sendable, Identifiable {
    public let kind: GroupPermissionKind
    public let title: String
    public let value: String
    public let access: GroupAccess
    /// `group-permission-edit-info`, …
    public let identifier: String

    public var id: String {
        identifier
    }
}

/// One tile of the action row. Call stays disabled until group calls (MSGR-10.4-XREPO); Poll is a future ticket.
public struct GroupAction: Equatable, Sendable {
    public let label: String
    /// The SF Symbol drawn above the label.
    public let symbol: String
    public let identifier: String
    public let isEnabled: Bool
}

/// The Group info screen's copy (design/msgr/Group.dc.html, MSGR-6.3-IOS), pure: the same `GroupInfo` always draws the
/// same strings, and every label the artboard spells is spelled here once.
public enum GroupInfoPresenter {
    /// The conversation header's way into this screen (its VoiceOver hint).
    public static let groupInfoTitle = "Group info"
    public static let backLabel = "Back to chats"
    public static let edit = "Edit"
    public static let permissionsTitle = "Permissions"
    public static let membersTitle = "Members"
    /// The Members header's button into Add members (MSGR-6.5-IOS).
    public static let addMembers = "Add members"
    public static let requestsTitle = "Requests"
    public static let inviteLinkTitle = "Invite link"
    public static let disappearingTitle = TimerPresenter.title
    public static let leave = "Leave group"
    public static let leaveConfirm = "Leave"
    public static let adminBadge = "Admin"
    public static let you = "You"
    public static let approve = "Approve"
    public static let reject = "Reject"
    public static let share = "Share"
    public static let copy = "Copy"
    public static let save = "Save"
    public static let cancel = "Cancel"
    public static let approvalToggle = "Admin approval"
    public static let pendingText = "Waiting for an admin to approve"
    public static let noMatches = "No messages"
    public static let failedText = "Could not update the group. Try again."
    public static let conflictText = "The group changed while you were editing. Try again."
    public static let loadFailedText = "This group could not be loaded."
    /// MSGR-33.4-IOS: the admins' destructive row below Leave group, and its alert.
    public static let disband = "Disband group"
    public static let disbandConfirm = "Disband"
    public static let disbandMessage =
        "This deletes the group and all of its messages and media from every member's devices. This can't be undone."
    public static let disbandingLabel = "Disbanding group"
    public static let disbandNotAllowedText = "Only admins can disband this group"
    public static let disbandFailedText = "Couldn't disband the group. Try again."

    /// The action row, in the artboard's order.
    public static let actions: [GroupAction] = [
        GroupAction(label: "Call", symbol: "video", identifier: "group-action-call", isEnabled: false),
        GroupAction(label: "Mentions", symbol: "bell", identifier: "group-action-mentions", isEnabled: true),
        GroupAction(label: "Search", symbol: "magnifyingglass", identifier: "group-action-search", isEnabled: true),
        GroupAction(label: "Poll", symbol: "chart.bar", identifier: "group-action-poll", isEnabled: false),
    ]

    /// "248 members · Building updates and meeting notes" ("1 member" in the singular; the description and its
    /// separator dropped when there is none).
    public static func memberLine(count: Int, description: String) -> String {
        let members = count == 1 ? "1 member" : "\(count) members"
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? members : "\(members) · \(trimmed)"
    }

    /// "Admins only" / "All members".
    public static func value(_ access: GroupAccess) -> String {
        switch access {
        case .admins: "Admins only"
        case .members: "All members"
        }
    }

    /// A permission's row title, as the artboard spells it.
    public static func title(_ kind: GroupPermissionKind) -> String {
        switch kind {
        case .editInfo: "Edit group info"
        case .addMembers: "Add members"
        case .sendMessages: "Send messages"
        case .pinMessages: "Pin messages"
        }
    }

    /// The four rows, Edit group info, Add members, Send messages, Pin messages.
    public static func permissionRows(_ info: GroupInfo) -> [GroupPermissionRow] {
        GroupPermissionKind.allCases.map { kind in
            GroupPermissionRow(
                kind: kind,
                title: title(kind),
                value: value(info.access(kind)),
                access: info.access(kind),
                identifier: identifier(kind)
            )
        }
    }

    /// `group-permission-` + the kebab-case title's last words (`edit-info`, `add-members`, …).
    public static func identifier(_ kind: GroupPermissionKind) -> String {
        switch kind {
        case .editInfo: "group-permission-edit-info"
        case .addMembers: "group-permission-add-members"
        case .sendMessages: "group-permission-send-messages"
        case .pinMessages: "group-permission-pin-messages"
        }
    }

    /// The Invite link row's value: "Admin approval on", "Admin approval off", or "Off" when there is no link.
    public static func inviteLinkValue(_ info: GroupInfo) -> String {
        guard info.inviteLink != nil else { return "Off" }
        return info.inviteLinkApproval ? "Admin approval on" : "Admin approval off"
    }

    /// The Disappearing messages row's value ("4 weeks", "Off").
    public static func timerValue(_ info: GroupInfo) -> String {
        DisappearingTimer.label(seconds: info.timerSeconds)
    }

    /// The header tile's label while it draws the group photo (MSGR-6.16-IOS): "Tenants Union, group photo".
    public static func photoLabel(for name: String) -> String {
        "\(name), group photo"
    }

    /// A member tile's text: "You" for this account (as the artboard draws it), the initials otherwise.
    public static func avatarText(_ member: GroupInfoMember) -> String {
        member.isSelf ? you : AvatarMonogram.initials(for: member.name)
    }

    /// A member tile's tint: the artboard's lime on moss for "You", a stable hash of the handle otherwise.
    public static func tintIndex(_ member: GroupInfoMember, count: Int = MsgrColor.avatarTints.count) -> Int {
        member.isSelf ? 0 : AvatarMonogram.tintIndex(for: member.id, count: count)
    }

    /// What VoiceOver reads for a member row: "Ines Vidal, Treasurer, Admin".
    public static func accessibilityLabel(_ member: GroupInfoMember) -> String {
        [member.name, member.label, member.isAdmin ? adminBadge : nil].compactMap(\.self).joined(separator: ", ")
    }

    /// The text for a failed action.
    public static func failureText(_ error: any Error) -> String {
        (error as? GroupActionError) == .conflict ? conflictText : failedText
    }

    /// MSGR-33.4-IOS: the Disband alert's title, "Disband Tenants Union?".
    public static func disbandTitle(_ name: String) -> String {
        "Disband \(name)?"
    }

    /// MSGR-33.4-IOS: the text for a failed disband — a 403 (`.notAllowed`) says only admins may, anything else
    /// (offline included) asks to try again. Never the generic `failureText`.
    public static func disbandFailureText(_ error: any Error) -> String {
        (error as? GroupActionError) == .notAllowed ? disbandNotAllowedText : disbandFailedText
    }

    /// The @mention candidates for `draft`: when its last word starts with "@", the roster names whose words start with
    /// what follows it (case-insensitive), in roster order; empty otherwise.
    public static func mentionCandidates(draft: String, names: [String]) -> [String] {
        guard let token = draft.split(separator: " ", omittingEmptySubsequences: false).last, token.hasPrefix("@")
        else { return [] }
        let query = token.dropFirst().lowercased()
        return names.filter { name in
            query.isEmpty || name.lowercased().split(separator: " ").contains { $0.hasPrefix(query) }
        }
    }

    /// `draft` with its trailing "@…" token replaced by "@<name> ".
    public static func completing(draft: String, with name: String) -> String {
        guard let at = draft.lastIndex(of: "@") else { return draft + "@\(name) " }
        return String(draft[..<at]) + "@\(name) "
    }
}
