import Foundation

/// Creates a group for the New message sheet's New group (MSGR-6.3-IOS). The app shell fills it with MsgrProtocol's
/// `GroupManager` (the name is sealed into the group state on the device; the relay never sees it); this module still
/// links no MsgrAPI or MsgrProtocol. Members join through the group's invite link (Group info → Invite link).
public protocol GroupCreating: Sendable {
    /// Creates a group named `name` with this account as its only admin and an invite link whose joins wait for an
    /// admin when `inviteApproval` is on. Returns the group conversation's id; throws when it could not be created.
    func createGroup(name: String, inviteApproval: Bool) async throws -> String
}

public extension ChatListModel {
    /// Whether New group is offered.
    var canCreateGroups: Bool {
        groupCreator != nil
    }

    /// New group: creates the group and returns its conversation id, or nil when the name is blank or creation failed.
    func createGroup(name: String, inviteApproval: Bool) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let groupCreator else { return nil }
        return try? await groupCreator.createGroup(name: trimmed, inviteApproval: inviteApproval)
    }
}
