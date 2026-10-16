import Foundation
import MsgrStorage

/// One of the four group permissions, in the artboard's order (design/msgr/Group.dc.html).
public enum GroupPermissionKind: String, CaseIterable, Equatable, Sendable {
    case editInfo
    case addMembers
    case sendMessages
    case pinMessages
}

/// A roster row as the Group info screen draws it. `id` is an opaque handle (never an aci).
public struct GroupInfoMember: Equatable, Sendable, Identifiable {
    public let id: String
    /// The display name ("You" for this account, "Unknown" when none is known).
    public let name: String
    /// The role line ("Floor 3 rep"), or nil.
    public let label: String?
    public let isAdmin: Bool
    public let isSelf: Bool

    public init(id: String, name: String, label: String?, isAdmin: Bool, isSelf: Bool) {
        self.id = id
        self.name = name
        self.label = label
        self.isAdmin = isAdmin
        self.isSelf = isSelf
    }
}

/// Everything the Group info screen shows. Carries no aci, no key and no ciphertext.
public struct GroupInfo: Equatable, Sendable {
    public var name: String
    public var description: String
    /// Active members (pending joiners excluded): the "248 members" count.
    public var memberCount: Int
    public var permissions: GroupPermissions
    /// The shareable `<base>/g/<linkId>`, or nil when the link is off.
    public var inviteLink: URL?
    public var inviteLinkApproval: Bool
    /// Seconds; 0 is Off.
    public var timerSeconds: Int
    /// Active members, this account first.
    public var members: [GroupInfoMember]
    /// Pending joiners (the admins' Requests section).
    public var requests: [GroupInfoMember]
    /// Whether this account is an admin.
    public var isAdmin: Bool
    /// Whether this account is itself waiting for an admin's approval.
    public var isPending: Bool

    public init(
        name: String,
        description: String,
        memberCount: Int,
        permissions: GroupPermissions,
        inviteLink: URL?,
        inviteLinkApproval: Bool,
        timerSeconds: Int,
        members: [GroupInfoMember],
        requests: [GroupInfoMember],
        isAdmin: Bool,
        isPending: Bool
    ) {
        self.name = name
        self.description = description
        self.memberCount = memberCount
        self.permissions = permissions
        self.inviteLink = inviteLink
        self.inviteLinkApproval = inviteLinkApproval
        self.timerSeconds = timerSeconds
        self.members = members
        self.requests = requests
        self.isAdmin = isAdmin
        self.isPending = isPending
    }

    /// Whether this account may edit the name and description (`editInfo`).
    public var canEditInfo: Bool {
        !isPending && (isAdmin || permissions.editInfo == .members)
    }

    /// The access level of `kind`.
    public func access(_ kind: GroupPermissionKind) -> GroupAccess {
        switch kind {
        case .editInfo: permissions.editInfo
        case .addMembers: permissions.addMembers
        case .sendMessages: permissions.sendMessages
        case .pinMessages: permissions.pinMessages
        }
    }
}

/// One message a Mentions or Search list shows.
public struct GroupMessageMatch: Equatable, Sendable, Identifiable {
    public let id: String
    /// The sender's name ("You" for this account's own messages).
    public let sender: String
    public let text: String

    public init(id: String, sender: String, text: String) {
        self.id = id
        self.sender = sender
        self.text = text
    }
}

/// Why a group action failed, as the screen tells it. Payload-free.
public enum GroupActionError: Error, Equatable, Sendable {
    /// The group changed on the server twice in a row (the one retry also hit a newer revision).
    case conflict
    /// Anything else: offline, not allowed, storage.
    case failed
}

/// What the Group info screen and the group conversation ask the group layer to do (MSGR-6.3-IOS). The app shell fills
/// it with MsgrProtocol's `GroupManager` and MsgrStorage's `GroupStore` (`LiveGroupManaging`); this module never links
/// MsgrProtocol, MsgrAPI or LibSignalClient, so the screen cannot reach the network or a key. Every method throws
/// `GroupActionError` (or a storage error) only.
public protocol GroupManaging: Sendable {
    /// The info screen's content for the group conversation `conversationID`.
    func groupInfo(conversationID: String) async throws -> GroupInfo
    /// Sets one permission (admins only).
    func setPermission(_ kind: GroupPermissionKind, to access: GroupAccess, conversationID: String) async throws
    /// Turns the invite link on (mint) or off (revoke).
    func setInviteLink(enabled: Bool, conversationID: String) async throws
    /// Whether joins through the link wait for an admin.
    func setInviteApproval(_ required: Bool, conversationID: String) async throws
    /// Approves a pending joiner (Requests).
    func approve(memberID: String, conversationID: String) async throws
    /// Rejects a pending joiner (Requests).
    func reject(memberID: String, conversationID: String) async throws
    /// Writes the disappearing-message timer into the group state.
    func setTimer(seconds: Int, conversationID: String) async throws
    /// Edit: a new name and description.
    func rename(name: String, description: String, conversationID: String) async throws
    /// Leave group.
    func leave(conversationID: String) async throws
    /// The roster's display names (this account excluded), for @mention autocomplete.
    func memberNames(conversationID: String) async throws -> [String]
    /// Messages in the group whose text contains `query` (case-insensitive), newest first.
    func search(conversationID: String, query: String) async throws -> [GroupMessageMatch]
    /// Messages mentioning this account (`@<your name>`), newest first.
    func mentions(conversationID: String) async throws -> [GroupMessageMatch]
}

/// Group management that does nothing: previews, direct conversations and a shell without a registered device.
public struct NoopGroupManaging: GroupManaging {
    public init() {}

    public func groupInfo(conversationID _: String) async throws -> GroupInfo {
        throw GroupActionError.failed
    }

    public func setPermission(_: GroupPermissionKind, to _: GroupAccess, conversationID _: String) async throws {}

    public func setInviteLink(enabled _: Bool, conversationID _: String) async throws {}

    public func setInviteApproval(_: Bool, conversationID _: String) async throws {}

    public func approve(memberID _: String, conversationID _: String) async throws {}

    public func reject(memberID _: String, conversationID _: String) async throws {}

    public func setTimer(seconds _: Int, conversationID _: String) async throws {}

    public func rename(name _: String, description _: String, conversationID _: String) async throws {}

    public func leave(conversationID _: String) async throws {}

    public func memberNames(conversationID _: String) async throws -> [String] {
        []
    }

    public func search(conversationID _: String, query _: String) async throws -> [GroupMessageMatch] {
        []
    }

    public func mentions(conversationID _: String) async throws -> [GroupMessageMatch] {
        []
    }
}
