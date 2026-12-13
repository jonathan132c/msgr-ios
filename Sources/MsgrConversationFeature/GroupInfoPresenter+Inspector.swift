import Foundation
import MsgrDesign
import MsgrStorage

/// The iPad info inspector's copy (MSGR-32.5-IOS, design/msgr/iPadGroupInfo.dc.html), pure like the rest of
/// `GroupInfoPresenter`: the same `GroupInfo` always draws the same strings, and every label the artboard spells is
/// spelled here once.
extension GroupInfoPresenter {
    /// The inspector header's titles and the Close button's labels.
    static let contactInfoTitle = "Contact info"
    static let closeGroupInfo = "Close group info"
    static let closeContactInfo = "Close contact info"
    /// The conversation header's Chat info button while the inspector shows (`aria-label="Hide chat info"`).
    static let hideChatInfo = "Hide chat info"
    static let seeAll = "See all"
    static let muteTile = "Mute"
    static let mutedTile = "Muted"
    static let muteFailedText = "Could not save. Try again."
    /// The group link row's title (the artboard's "Group link"; Group info's own is "Invite link").
    static let groupLinkTitle = "Group link"

    /// How many members the inspector previews before See all.
    static let membersPreviewCount = MsgrMetric.inspectorMembersPreviewCount

    /// The Mute tile's label: "Mute", and "Muted" once the stored flag is set.
    static func muteLabel(isMuted: Bool) -> String {
        isMuted ? mutedTile : muteTile
    }

    /// The hero's caption: "18 members · you’re an admin" for an admin, "18 members" otherwise.
    static func inspectorMemberLine(count: Int, isAdmin: Bool) -> String {
        let members = count == 1 ? "1 member" : "\(count) members"
        return isAdmin ? "\(members) · you’re an admin" : members
    }

    /// The members header: "18 members".
    static func membersHeader(count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    /// The Group link row's value: "Admin approval" while the link needs it, "On" while it does not, "Off" with none.
    static func inspectorLinkValue(_ info: GroupInfo) -> String {
        guard info.inviteLink != nil else { return "Off" }
        return info.inviteLinkApproval ? approvalToggle : "On"
    }

    /// A previewed member's role line: "Admin" for an admin, "" otherwise.
    static func inspectorRole(_ member: GroupInfoMember) -> String {
        member.isAdmin ? adminBadge : ""
    }

    /// A previewed member row's VoiceOver label. The row is ONE element, so (MSGR-33.7-IOS) a member whose flag is true
    /// reads the warning dot as the label's last phrase: "Ines Vidal, Allows screenshots".
    static func inspectorMemberLabel(_ member: GroupInfoMember) -> String {
        let label = accessibilityLabel(member)
        return member.allowsScreenshots ? "\(label), \(MsgrScreenshotWarningDot.label)" : label
    }

    /// The members the inspector previews: the first `membersPreviewCount`, in the roster's order (this account first).
    static func previewMembers(_ members: [GroupInfoMember]) -> [GroupInfoMember] {
        Array(members.prefix(membersPreviewCount))
    }

    /// The Close button's label for a group or a contact.
    static func closeLabel(isGroup: Bool) -> String {
        isGroup ? closeGroupInfo : closeContactInfo
    }

    /// The header's title for a group or a contact.
    static func inspectorTitle(isGroup: Bool) -> String {
        isGroup ? groupInfoTitle : contactInfoTitle
    }

    /// The four tiles, in the artboard's order. Audio and Video wait for group calls (MSGR-10.4-XREPO), as the compact
    /// screen's Call does; Mute and Search are live.
    static let inspectorActions: [GroupAction] = [
        GroupAction(label: "Audio", symbol: "phone", identifier: "group-inspector-action-audio", isEnabled: false),
        GroupAction(label: "Video", symbol: "video", identifier: "group-inspector-action-video", isEnabled: false),
        GroupAction(label: muteTile, symbol: "bell", identifier: "group-inspector-action-mute", isEnabled: true),
        GroupAction(
            label: "Search", symbol: "magnifyingglass", identifier: "group-inspector-action-search", isEnabled: true
        ),
    ]
}
