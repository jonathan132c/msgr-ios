import Foundation

/// Who a group permission admits (MSGR-6.3-IOS). Mirrors the server's `admins` / `members` levels and the v10
/// permission CHECKs.
public enum GroupAccess: String, Equatable, Sendable, CaseIterable {
    /// Only admins.
    case admins
    /// Every member that is not pending.
    case members
}

/// The four permissions a group carries, as the server stores them (`permissions` on `POST` / `PATCH /groups`).
public struct GroupPermissions: Equatable, Sendable {
    public var addMembers: GroupAccess
    public var sendMessages: GroupAccess
    public var editInfo: GroupAccess
    public var pinMessages: GroupAccess

    public init(addMembers: GroupAccess, sendMessages: GroupAccess, editInfo: GroupAccess, pinMessages: GroupAccess) {
        self.addMembers = addMembers
        self.sendMessages = sendMessages
        self.editInfo = editInfo
        self.pinMessages = pinMessages
    }

    /// A new group's permissions: anyone adds and sends, only admins edit the info and pin.
    public static let defaults = GroupPermissions(
        addMembers: .members,
        sendMessages: .members,
        editInfo: .admins,
        pinMessages: .admins
    )
}

/// A roster row's role. Mirrors the server's `admin` / `member` / `pending` and the v10 CHECK.
public enum GroupRole: String, Equatable, Sendable {
    case admin
    case member
    /// Joined through an invite link that needs an admin's approval; satisfies no permission.
    case pending
}

/// This device's own standing in a group.
public enum GroupMembership: String, Equatable, Sendable {
    case member
    /// Asked to join through an approval link; waiting for an admin.
    case pending
    case left
}

/// One roster row. `aci` is lowercased; it stays inside storage and the protocol layer (screens get `memberID`).
public struct GroupMember: Equatable, Sendable {
    public var aci: String
    public var role: GroupRole
    /// A name this device knows for the member (never sent anywhere), or nil.
    public var displayName: String?
    /// The member's role line ("Floor 3 rep"), or nil.
    public var label: String?

    public init(aci: String, role: GroupRole, displayName: String? = nil, label: String? = nil) {
        self.aci = aci.lowercased()
        self.role = role
        self.displayName = displayName
        self.label = label
    }
}

/// A group as this device holds it: the decrypted state (name, description, avatar, timer), the server's roster,
/// permissions and revision, the key the state is sealed under, and local bookkeeping.
///
/// Its `description` property is the group's description text, so the type deliberately does not conform to
/// `CustomStringConvertible`: nothing here is meant to be interpolated into a log or an error.
public struct GroupRecord: Equatable, Sendable {
    /// The server's group id, lowercased; also the sender-key distribution id.
    public var id: String
    /// The 32-byte group key, or nil while no `groupKey` document has arrived.
    public var key: Data?
    public var revision: Int
    /// The group name (the conversation title), or nil before the state was decrypted.
    public var name: String?
    public var description: String
    public var avatarAttachmentId: String?
    /// The disappearing-message timer in seconds (0 = Off), stored as the conversation's timer.
    public var timerSeconds: Int
    public var permissions: GroupPermissions
    /// The minted invite link id (32 hex characters), or nil when there is no link.
    public var inviteLinkId: String?
    public var inviteLinkApproval: Bool
    public var membership: GroupMembership
    /// The roster in display order.
    public var members: [GroupMember]
    /// Whether this device's current sender key reached every member.
    public var senderKeyDistributed: Bool
    /// False for a placeholder: a group seeded by an unverified 1:1 `groupKey` or group text for an id this device did
    /// not know (its roster and key are only what that sender chose). Such a group takes the next `groupKey` from
    /// anyone; `GroupManager.refresh` confirms it once the server's state opens under the stored key.
    public var serverConfirmed: Bool
    /// MSGR-33.10-IOS: the admin's screenshot requirement (`groups.block_screenshotters`), as the relay last returned
    /// it; `GroupStore` is the only writer of the column.
    public var blockScreenshotters: Bool

    public init(
        id: String,
        key: Data?,
        revision: Int,
        name: String?,
        description: String = "",
        avatarAttachmentId: String? = nil,
        timerSeconds: Int = 0,
        permissions: GroupPermissions = .defaults,
        inviteLinkId: String? = nil,
        inviteLinkApproval: Bool = false,
        membership: GroupMembership = .member,
        members: [GroupMember] = [],
        senderKeyDistributed: Bool = false,
        serverConfirmed: Bool = true,
        blockScreenshotters: Bool = false
    ) {
        self.blockScreenshotters = blockScreenshotters
        self.id = id.lowercased()
        self.key = key
        self.revision = revision
        self.name = name
        self.description = description
        self.avatarAttachmentId = avatarAttachmentId
        self.timerSeconds = timerSeconds
        self.permissions = permissions
        self.inviteLinkId = inviteLinkId
        self.inviteLinkApproval = inviteLinkApproval
        self.membership = membership
        self.members = members
        self.senderKeyDistributed = senderKeyDistributed
        self.serverConfirmed = serverConfirmed
    }

    /// The role of `aci` (any case), or nil when it is not on the roster.
    public func role(of aci: String) -> GroupRole? {
        let lowered = aci.lowercased()
        return members.first { $0.aci == lowered }?.role
    }

    /// The members that receive messages: everyone not pending, except `excluding` (this account).
    public func recipients(excluding aci: String) -> [String] {
        let own = aci.lowercased()
        return members.filter { $0.role != .pending && $0.aci != own }.map(\.aci)
    }
}

/// One roster row as the group info screen gets it: an opaque `memberID` instead of the aci, the display name and
/// role line, and whether it is this account.
public struct GroupMemberSnapshot: Equatable, Sendable, Identifiable {
    /// An opaque local handle (never the aci): what Approve / Reject name.
    public let memberID: String
    /// The name this device knows (the member's direct conversation title, else the roster's display name), or nil.
    public let name: String?
    public let label: String?
    public let role: GroupRole
    public let isSelf: Bool
    /// Whether this member's primary device allows screenshots (MSGR-33.7-IOS, `peer_profiles.screenshots_allowed`);
    /// always false for this account's own row (its setting is local, not a fetched profile).
    public let allowsScreenshots: Bool

    public var id: String {
        memberID
    }

    public init(
        memberID: String,
        name: String?,
        label: String?,
        role: GroupRole,
        isSelf: Bool,
        allowsScreenshots: Bool = false
    ) {
        self.memberID = memberID
        self.name = name
        self.label = label
        self.role = role
        self.isSelf = isSelf
        self.allowsScreenshots = allowsScreenshots
    }
}

/// The group info screen's data, read in one database read. Carries no aci and no key.
public struct GroupInfoSnapshot: Equatable, Sendable {
    public let groupID: String
    public let conversationID: String
    public let name: String?
    public let description: String
    public let timerSeconds: Int
    public let permissions: GroupPermissions
    public let inviteLinkId: String?
    public let inviteLinkApproval: Bool
    public let membership: GroupMembership
    /// The roster, this account first, then in roster order; pending rows included (the screen splits them out).
    public let members: [GroupMemberSnapshot]
    /// MSGR-6.16-IOS: the group's decrypted photo (JPEG), or nil — the header then draws the initials.
    public let avatar: Data?
    /// MSGR-33.10-IOS: the group's screenshot requirement (an admin's switch).
    public let blockScreenshotters: Bool

    public init(
        groupID: String,
        conversationID: String,
        name: String?,
        description: String,
        timerSeconds: Int,
        permissions: GroupPermissions,
        inviteLinkId: String?,
        inviteLinkApproval: Bool,
        membership: GroupMembership,
        members: [GroupMemberSnapshot],
        avatar: Data? = nil,
        blockScreenshotters: Bool = false
    ) {
        self.blockScreenshotters = blockScreenshotters
        self.avatar = avatar
        self.groupID = groupID
        self.conversationID = conversationID
        self.name = name
        self.description = description
        self.timerSeconds = timerSeconds
        self.permissions = permissions
        self.inviteLinkId = inviteLinkId
        self.inviteLinkApproval = inviteLinkApproval
        self.membership = membership
        self.members = members
    }
}
