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
    /// MSGR-33.7-IOS: the member's phone allows screenshots (their published flag opened to true): the avatar tile
    /// draws the warning dot. False for this account's own row.
    public let screenshotsAllowed: Bool

    public init(
        id: String,
        name: String,
        label: String?,
        isAdmin: Bool,
        isSelf: Bool,
        screenshotsAllowed: Bool = false
    ) {
        self.screenshotsAllowed = screenshotsAllowed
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
    /// MSGR-6.16-IOS: the group photo's decrypted JPEG, drawn in the header instead of the initials; nil = initials.
    public var picture: Data?
    /// MSGR-33.10-IOS: whether the group's admins require every member's device to block screenshots.
    public var blockScreenshotters: Bool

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
        isPending: Bool,
        picture: Data? = nil,
        blockScreenshotters: Bool = false
    ) {
        self.blockScreenshotters = blockScreenshotters
        self.picture = picture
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

    /// Whether this account may add people (MSGR-6.5-IOS): the `addMembers` permission is satisfied by its role —
    /// anyone when it is "All members", only an admin when it is "Admins only" — and never while it is itself pending.
    public var canAddMembers: Bool {
        !isPending && (isAdmin || permissions.addMembers == .members)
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
    /// The server refused the change for this account's role (a 403; MSGR-6.5-IOS: "Only admins can add members now").
    case notAllowed
    /// Anything else: offline, storage.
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
    /// MSGR-33.10-IOS: requires (or stops requiring) every member's device to block screenshots (admins only; PATCH
    /// `blockScreenshotters`). Throws `GroupActionError.notAllowed` on a 403, `.failed` otherwise; nothing changed
    /// then.
    func setBlockScreenshotters(_ on: Bool, conversationID: String) async throws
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
    /// Disband group (MSGR-33.4-IOS, admins only): deletes the group on the server, sends every member's devices the
    /// disband and wipes it from this device. Throws `GroupActionError.notAllowed` on a 403 and `.failed` otherwise;
    /// after a throw nothing was sent and nothing deleted.
    func disband(conversationID: String) async throws
    /// The roster's display names (this account excluded), for @mention autocomplete.
    func memberNames(conversationID: String) async throws -> [String]
    /// Messages in the group whose text contains `query` (case-insensitive), newest first.
    func search(conversationID: String, query: String) async throws -> [GroupMessageMatch]
    /// Messages mentioning this account (`@<your name>`), newest first.
    func mentions(conversationID: String) async throws -> [GroupMessageMatch]
    /// Reports local safety-number verification for the supplied opaque candidate handles.
    func observeVerifiedMemberHandles(for ids: Set<String>, _ update: @MainActor @Sendable (Set<String>) -> Void) async
    /// MSGR-33.7-IOS: reports which of the supplied opaque candidate handles' stored "allows screenshots" flag is true,
    /// now and after every change, until cancelled. Unreadable reports none.
    func observeScreenshotsAllowedHandles(
        for ids: Set<String>,
        _ update: @MainActor @Sendable (Set<String>) -> Void
    ) async
    /// Add members (MSGR-6.5-IOS): the people of this account's 1:1 chats, newest first, and its matched contacts (or
    /// why there are none), each person under ONE opaque handle in both lists. Read locally; never asks for Contacts.
    func addMemberCandidates(conversationID: String) async throws -> AddMemberCandidates
    /// The Contacts lookup: Find contacts' Continue (the in-context prompt, only while not determined), its Try again,
    /// and the search `addMemberCandidates` leaves `.searching` (access already granted, so nothing is prompted).
    func requestContactsAccess(conversationID: String) async -> AddMemberContacts
    /// Opens the system Settings app (Contacts denied, or limited with no matches).
    func openContactsSettings() async
    /// Adds the people behind `memberIDs` (handles from `addMemberCandidates`) as members in ONE change and returns
    /// their names exactly as the group's "You added …" row names them, in `memberIDs` order. Throws
    /// `GroupActionError.notAllowed` on a 403, `.conflict` after the one retry, `.failed` otherwise.
    func addMembers(_ memberIDs: [String], conversationID: String) async throws -> [String]
}

public extension GroupManaging {
    func observeVerifiedMemberHandles(for _: Set<String>, _ update: @MainActor @Sendable (Set<String>) -> Void) async {
        await update([])
    }

    /// Reports nothing: each candidate keeps the flag it was read with.
    func observeScreenshotsAllowedHandles(
        for _: Set<String>,
        _: @MainActor @Sendable (Set<String>) -> Void
    ) async {}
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

    public func setBlockScreenshotters(_: Bool, conversationID _: String) async throws {}

    public func approve(memberID _: String, conversationID _: String) async throws {}

    public func reject(memberID _: String, conversationID _: String) async throws {}

    public func setTimer(seconds _: Int, conversationID _: String) async throws {}

    public func rename(name _: String, description _: String, conversationID _: String) async throws {}

    public func leave(conversationID _: String) async throws {}

    public func disband(conversationID _: String) async throws {
        throw GroupActionError.failed
    }

    public func memberNames(conversationID _: String) async throws -> [String] {
        []
    }

    public func search(conversationID _: String, query _: String) async throws -> [GroupMessageMatch] {
        []
    }

    public func mentions(conversationID _: String) async throws -> [GroupMessageMatch] {
        []
    }

    public func addMemberCandidates(conversationID _: String) async throws -> AddMemberCandidates {
        throw GroupActionError.failed
    }

    public func requestContactsAccess(conversationID _: String) async -> AddMemberContacts {
        .denied
    }

    public func openContactsSettings() async {}

    public func addMembers(_: [String], conversationID _: String) async throws -> [String] {
        throw GroupActionError.failed
    }
}
