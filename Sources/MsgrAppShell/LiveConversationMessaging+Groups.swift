import Foundation
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage

/// The Group info screen's and the group conversation's `GroupManaging` over the real pipeline (MSGR-6.3-IOS):
/// MsgrProtocol's `GroupManager` and MsgrStorage's `GroupStore`, on the same lazily built parts (and the same
/// `MessageSender`) as the conversation's messaging. Member handles are resolved to acis only here, inside the shell;
/// every failure reaches the screen as a payload-free `GroupActionError`. Nothing here logs.
extension LiveConversationMessaging: GroupManaging {
    func groupInfo(conversationID: String) async throws -> GroupInfo {
        let parts = try resolve()
        guard let record = try parts.groups.group(conversationID: conversationID) else {
            throw GroupActionError.failed
        }
        if record.membership != .left {
            // Best effort: offline (or still pending, 403) shows the stored copy. MSGR-6.16-IOS: the screen reads this
            // snapshot once, so it waits for the photo pass the refresh started (a new photo, or a removal).
            _ = try? await parts.manager.refreshSettlingAvatar(groupID: record.id)
        }
        let snapshot = try parts.groups.info(conversationID: conversationID, localAci: credential.aci)
        return Self.info(snapshot, baseURL: baseURL, ownAllowsScreenshots: ownAllowsScreenshots)
    }

    /// The stored roster, live (MSGR-33.7-IOS): `GroupStore.infoUpdates` re-reads the snapshot after every committed
    /// change it read — a peer profile's screenshot flag included — mapped exactly as `groupInfo` maps it. No refresh,
    /// no network; a failed read (or an unbuildable store) ends it, and the screen keeps what it shows.
    func observeGroupInfo(conversationID: String, _ update: @MainActor @Sendable (GroupInfo) -> Void) async {
        guard let parts = try? resolve() else { return }
        let baseURL = baseURL
        let updates = parts.groups.infoUpdates(conversationID: conversationID, localAci: credential.aci)
        do {
            for try await snapshot in updates {
                guard !Task.isCancelled else { return }
                await update(Self.info(snapshot, baseURL: baseURL, ownAllowsScreenshots: ownAllowsScreenshots))
            }
        } catch {
            return
        }
    }

    /// Whether this account's own row carries the screenshot warning dot (MSGR-33.7-IOS): only on the primary device,
    /// whose Block screenshots setting IS the account's published flag, and only while the setting reads as off (an
    /// unreadable store answers `unreadableFallback`, whose Block screenshots is on, so no dot). A linked device's own
    /// setting is not the account's, so it shows none.
    var ownAllowsScreenshots: Bool {
        credential.deviceId == 1 && !preferences().blockScreenshots
    }

    func setPermission(_ kind: GroupPermissionKind, to access: GroupAccess, conversationID: String) async throws {
        let record = try group(conversationID)
        var permissions = record.permissions
        switch kind {
        case .editInfo: permissions.editInfo = access
        case .addMembers: permissions.addMembers = access
        case .sendMessages: permissions.sendMessages = access
        case .pinMessages: permissions.pinMessages = access
        }
        try await update(record, GroupChange(permissions: permissions))
    }

    func setInviteLink(enabled: Bool, conversationID: String) async throws {
        let record = try group(conversationID)
        do {
            try await resolve().manager.setInviteLink(groupID: record.id, enabled: enabled)
        } catch {
            throw Self.actionError(error)
        }
    }

    func setInviteApproval(_ required: Bool, conversationID: String) async throws {
        try await update(group(conversationID), GroupChange(inviteLinkApproval: required))
    }

    /// MSGR-33.10-IOS: the admins' Require screenshot blocking switch, ONE PATCH; a 403 reaches the screen as
    /// `.notAllowed` ("Only admins can change this"), anything else as `.failed`.
    func setBlockScreenshotters(_ on: Bool, conversationID: String) async throws {
        try await update(group(conversationID), GroupChange(blockScreenshotters: on))
    }

    func approve(memberID: String, conversationID: String) async throws {
        let record = try group(conversationID)
        guard let aci = try resolve().groups.aci(memberID: memberID) else { throw GroupActionError.failed }
        try await update(record, GroupChange(approveMembers: [aci]))
    }

    func reject(memberID: String, conversationID: String) async throws {
        let record = try group(conversationID)
        guard let aci = try resolve().groups.aci(memberID: memberID) else { throw GroupActionError.failed }
        try await update(record, GroupChange(removeMembers: [aci]))
    }

    func setTimer(seconds: Int, conversationID: String) async throws {
        try await update(group(conversationID), GroupChange(timerSeconds: seconds))
    }

    func rename(name: String, description: String, conversationID: String) async throws {
        try await update(group(conversationID), GroupChange(name: name, description: description))
    }

    func leave(conversationID: String) async throws {
        let record = try group(conversationID)
        do {
            try await resolve().manager.leave(groupID: record.id)
        } catch {
            throw Self.actionError(error)
        }
    }

    /// MSGR-33.4-IOS: `GroupManager.disband` (DELETE, then the documents, then the ONE wipe); a 403 reaches the screen
    /// as `.notAllowed`, anything else as `.failed`.
    func disband(conversationID: String) async throws {
        let record = try group(conversationID)
        do {
            try await resolve().manager.disband(groupID: record.id)
        } catch {
            throw Self.actionError(error)
        }
    }

    func memberNames(conversationID: String) async throws -> [String] {
        let snapshot = try resolve().groups.info(conversationID: conversationID, localAci: credential.aci)
        return snapshot.members.filter { !$0.isSelf && $0.role != .pending }.compactMap(\.name)
    }

    func search(conversationID: String, query: String) async throws -> [GroupMessageMatch] {
        try matches(conversationID: conversationID) { $0.localizedCaseInsensitiveContains(query) }
    }

    func mentions(conversationID: String) async throws -> [GroupMessageMatch] {
        let snapshot = try resolve().groups.info(conversationID: conversationID, localAci: credential.aci)
        guard let own = snapshot.members.first(where: \.isSelf)?.name else { return [] }
        // The one mention rule, shared with the in-app incoming sound (MSGR-20.8-IOS).
        return try matches(conversationID: conversationID) { IncomingSoundContext.mentions($0, ownName: own) }
    }

    /// New group: creates it with this account as its only admin and turns its invite link on. Returns the group
    /// conversation's id.
    func createGroup(name: String, inviteApproval: Bool) async throws -> String {
        let parts = try resolve()
        do {
            let record = try await parts.manager.create(name: name, members: [], inviteLinkApproval: inviteApproval)
            try await parts.manager.setInviteLink(groupID: record.id, enabled: true)
            guard let conversationID = try parts.groups.conversationID(groupID: record.id) else {
                throw GroupActionError.failed
            }
            return conversationID
        } catch {
            throw Self.actionError(error)
        }
    }

    /// Joins through an invite link (`<base>/g/<linkId>`, the shell's universal-link handler).
    func join(linkId: String) async throws -> GroupJoinOutcome {
        do {
            return try await resolve().manager.join(linkId: linkId)
        } catch {
            throw Self.actionError(error)
        }
    }

    // MARK: - Helpers

    private func group(_ conversationID: String) throws -> GroupRecord {
        guard let record = try resolve().groups.group(conversationID: conversationID) else {
            throw GroupActionError.failed
        }
        return record
    }

    private func update(_ record: GroupRecord, _ change: GroupChange) async throws {
        do {
            try await resolve().manager.update(groupID: record.id, change)
        } catch {
            throw Self.actionError(error)
        }
    }

    private func matches(conversationID: String, where test: (String) -> Bool) throws -> [GroupMessageMatch] {
        // MSGR-33.10-IOS: a locked group (its admins' requirement applies while this device allows screenshots) returns
        // nothing from in-chat search or Mentions; the messages are kept and appear once unlocked.
        let messages = try resolve().messages
        guard !messages.isScreenshotLocked(conversationID: conversationID) else { return [] }
        let snapshot = try messages.snapshot(conversationID: conversationID)
        return snapshot.messages.reversed().compactMap { message in
            guard message.kind == .text, let body = message.body, test(body) else { return nil }
            let sender = message.direction == .outgoing ? GroupInfoPresenter.you : (message.senderName ?? "Unknown")
            return GroupMessageMatch(id: message.id, sender: sender, text: body)
        }
    }

    /// The screen's payload-free failure: a second 409 is `.conflict`, a 403 `.notAllowed` (MSGR-6.5-IOS: "Only admins
    /// can add members now"), anything else `.failed`.
    static func actionError(_ error: any Error) -> GroupActionError {
        switch error as? GroupFailure {
        case .revisionConflict: .conflict
        case .forbidden: .notAllowed
        default: .failed
        }
    }

    /// The screen's `GroupInfo` for a stored snapshot: "You" for this account, "Unknown" for an unnamed member, the
    /// invite link as `<base>/g/<linkId>`. MSGR-33.7-IOS: each other member carries the stored flag of its profile; the
    /// own row takes `ownAllowsScreenshots` (the local setting, see `ownAllowsScreenshots`).
    static func info(_ snapshot: GroupInfoSnapshot, baseURL: URL, ownAllowsScreenshots: Bool = false) -> GroupInfo {
        let members = snapshot.members.map { member in
            GroupInfoMember(
                id: member.memberID,
                name: member.isSelf ? GroupInfoPresenter.you : (member.name ?? ConversationPresenter.unknownName),
                label: member.label,
                isAdmin: member.role == .admin,
                isSelf: member.isSelf,
                allowsScreenshots: member.isSelf ? ownAllowsScreenshots : member.allowsScreenshots
            )
        }
        let pending = Set(snapshot.members.filter { $0.role == .pending }.map(\.memberID))
        let own = snapshot.members.first(where: \.isSelf)
        return GroupInfo(
            name: snapshot.name ?? ConversationPresenter.unknownName,
            description: snapshot.description,
            memberCount: members.count - pending.count,
            permissions: snapshot.permissions,
            inviteLink: snapshot.inviteLinkId.map { baseURL.appending(component: "g").appending(component: $0) },
            inviteLinkApproval: snapshot.inviteLinkApproval,
            timerSeconds: snapshot.timerSeconds,
            members: members.filter { !pending.contains($0.id) },
            requests: members.filter { pending.contains($0.id) && !$0.isSelf },
            isAdmin: own?.role == .admin,
            isPending: snapshot.membership == .pending || own?.role == .pending,
            picture: snapshot.avatar,
            blockScreenshotters: snapshot.blockScreenshotters
        )
    }
}
