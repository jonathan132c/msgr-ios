import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Creates and manages groups over MSGR-6.1-SERVER's routes (MSGR-6.3-IOS). macOS-buildable: no SwiftUI.
///
/// Invariants:
/// - A new group gets a fresh 32-byte key from `SecRandomCopyBytes` (`GroupStateCipher.randomKey`, injectable for
///   tests), kept only in the encrypted store; the name, description, avatar and timer reach the relay only as
///   `stateCiphertext` (AES-GCM under that key, `GroupStateCipher`).
/// - The key reaches a member only inside a 1:1 LibSignalClient-encrypted `groupKey` document: to each added or
///   approved member, and — whenever an admin removes an active member — a NEW key (and the state re-sealed under it,
///   in the same PATCH) goes to every remaining member, while every sender key of the group is forgotten so the next
///   send redistributes. A voluntary leave rotates no key: every remaining member forgets the group's sender keys on
///   its next `refresh` (which `sendText` runs first), so no later chain reaches the leaver.
/// - A placeholder (seeded by an unverified 1:1 `groupKey` or group text) is unconfirmed until `refresh` opens the
///   server's state under its key; a key the state does not open under is forgotten.
/// - `PATCH /groups/{id}` carries the revision the change was planned against. A 409 refetches (`GET`), re-plans the
///   change on the fresh copy and retries EXACTLY once with the revision the 409 named; a second 409 is
///   `.revisionConflict`.
/// - Errors are payload-free `GroupFailure`s; nothing here logs, and no group name or member reaches an error.
public actor GroupManager {
    let groups: GroupStore
    let sender: MessageSender
    let client: MsgrClient
    let clock: PreKeyClock
    let makeKey: @Sendable () -> Data
    /// MSGR-6.16-IOS: the group photo pass running per group id, off `refresh`'s path (`GroupManager+Avatar`).
    var avatarTasks: [String: Task<GroupAvatarOutcome, Never>] = [:]
    /// MSGR-6.16-IOS: per group id, the photo id whose last pass failed and when it may be tried again.
    var avatarBackoff: [String: GroupAvatarBackoff] = [:]

    /// `client` must carry this device's credential (the routes are device-auth and its aci marks "You").
    public init(
        groups: GroupStore,
        sender: MessageSender,
        client: MsgrClient,
        clock: PreKeyClock = .system,
        makeKey: @escaping @Sendable () -> Data = { GroupStateCipher.randomKey() }
    ) {
        self.groups = groups
        self.sender = sender
        self.client = client
        self.clock = clock
        self.makeKey = makeKey
    }

    // MARK: - Create

    /// Creates a group named `name` with this account as admin and `members` (acis) as members, stores it, and sends
    /// the key to every member. Returns the stored record.
    @discardableResult
    public func create(
        name: String,
        description: String = "",
        members: [String],
        permissions: GroupPermissions = .defaults,
        inviteLinkApproval: Bool = false,
        timerSeconds: Int = 0
    ) async throws(GroupFailure) -> GroupRecord {
        let own = try ownAci()
        let others = Self.unique(members.map { $0.lowercased() }.filter { $0 != own })
        let key = makeKey()
        let state = GroupState(
            name: name,
            description: description,
            timerSeconds: DisappearingTimer.normalized(timerSeconds)
        )
        let request = try CreateGroupRequest(
            members: others.map { GroupMemberWire(aci: $0, role: GroupRole.member.rawValue) },
            stateCiphertext: GroupStateCipher.seal(state, key: key),
            permissions: Self.wire(permissions),
            inviteLinkApproval: inviteLinkApproval
        )
        let created: CreateGroupResponse
        do throws(MsgrAPIError) {
            created = try await client.createGroup(request)
        } catch {
            throw Self.failure(error)
        }
        let record = GroupRecord(
            id: created.id,
            key: key,
            revision: created.revision,
            name: name,
            description: description,
            timerSeconds: state.timerSeconds,
            permissions: permissions,
            inviteLinkApproval: inviteLinkApproval,
            members: [GroupMember(aci: own, role: .admin)] + others.map { GroupMember(aci: $0, role: .member) }
        )
        try storage { _ = try groups.save(record) }
        try systemRow(record.id, GroupPresenterText.created)
        try await distributeKey(record, to: others)
        return record
    }

    // MARK: - Read

    /// `GET /groups/{id}`: replaces the local roster, permissions and revision with the server's and decrypts the state
    /// with the stored key (keeping the stored state when there is no key yet). Returns the stored record.
    ///
    /// - A state that opens under the stored key confirms the group (`serverConfirmed`). A placeholder's key the state
    ///   does NOT open under was planted by the unverified 1:1 sender that seeded it: it is forgotten with every sender
    ///   key, and the group stays unconfirmed, so the real admin's `groupKey` still applies. A confirmed group keeps
    ///   its key either way (a relay serving garbage cannot make it drop one).
    /// - An active member who is gone from the server's roster (a voluntary leave, which rotates nothing) makes this
    ///   device forget every sender key of the group and clear `senderKeyDistributed`, so the next send redistributes a
    ///   chain the leaver never received; the leaver is no longer owed the key.
    /// - MSGR-6.16-IOS: a state that opened then schedules the group photo pass (`GroupManager+Avatar`) and returns
    ///   without waiting for it, so a send never waits on a photo download: downloaded when its `avatarAttachmentId`
    ///   is new, cleared when it names none, kept (and retried only after a backoff) when the download or blob fails.
    @discardableResult
    public func refresh(groupID: String) async throws(GroupFailure) -> GroupRecord {
        let own = try ownAci()
        let response: GroupResponse
        do throws(MsgrAPIError) {
            response = try await client.fetchGroup(id: groupID.lowercased())
        } catch {
            throw Self.failure(error)
        }
        var record = try storage { try groups.group(id: groupID) }
            ?? GroupRecord(id: response.id, key: nil, revision: 0, name: nil, serverConfirmed: false)
        let previous = record.members
        record.revision = response.revision
        record.members = response.members.compactMap { wire in
            GroupRole(rawValue: wire.role).map { GroupMember(aci: wire.aci, role: $0) }
        }
        record.permissions = Self.permissions(response.permissions) ?? record.permissions
        record.inviteLinkApproval = response.inviteLinkApproval
        record.membership = switch record.role(of: own) {
        case .pending: .pending
        case nil: .left
        default: .member
        }
        let departed = Self.departed(from: previous, to: record.members, own: own)
        let applied = Self.applyState(response.stateCiphertext, to: &record)
        let forget = !departed.isEmpty || applied.forgotKey
        if forget {
            record.senderKeyDistributed = false
        }
        let saved = record
        try storage {
            _ = try groups.save(saved)
            if forget {
                try groups.forgetSenderKeys(groupID: saved.id)
            }
            if !departed.isEmpty {
                try groups.removePendingKeyRecipients(groupID: saved.id, departed)
            }
        }
        // MSGR-6.16-IOS: the group photo, only when the server's state opened under the stored key; never awaited here.
        if let opened = applied.avatar {
            scheduleAvatar(groupID: saved.id, opened)
        }
        return saved
    }

    /// `refresh`'s state step: the server's `ciphertext` opened under `record`'s key fills in the name, description,
    /// photo id and timer and confirms the group, and yields the photo pass's input; a placeholder's key it does not
    /// open under is dropped (`forgotKey`); a confirmed group, or one with no key, keeps everything.
    private static func applyState(
        _ ciphertext: Data,
        to record: inout GroupRecord
    ) -> (avatar: GroupAvatarRequest?, forgotKey: Bool) {
        guard let key = record.key else { return (nil, false) }
        guard let state = try? GroupStateCipher.open(ciphertext, key: key) else {
            guard !record.serverConfirmed else { return (nil, false) }
            record.key = nil
            return (nil, true)
        }
        record.name = state.name
        record.description = state.description
        record.avatarAttachmentId = state.avatarAttachmentId
        record.timerSeconds = state.timerSeconds
        record.serverConfirmed = true
        return (GroupAvatarRequest(key: key, attachmentId: state.avatarAttachmentId), false)
    }

    // MARK: - Send

    /// Sends `body` to the group conversation `conversationID` after taking the roster from the server (`refresh`).
    /// Only the device that removes a member updates its own roster, and a voluntary leave rotates no key, so every
    /// other member learns of a removal or leave only from the server: without this refresh the next send would hand
    /// this device's sender key to whoever the stale roster still lists, and after a leave would keep using a chain the
    /// leaver holds (the refresh forgets the group's sender keys, so this send redistributes a fresh one). When
    /// the roster cannot be fetched (offline), a group whose sender key still has to be distributed fails with
    /// `.network` and nothing leaves (`MessageSender.sendGroupText`'s `rosterConfirmed`). Returns the message id.
    @discardableResult
    public func sendText(
        conversationID: String,
        body: String,
        messageID: String? = nil
    ) async throws(MessageSendFailure) -> String {
        let stored: GroupRecord?
        do throws(MsgrStorageError) {
            stored = try groups.group(conversationID: conversationID)
        } catch {
            throw .storage
        }
        guard let stored else { throw .conversationNotFound }
        let refreshed = try? await refresh(groupID: stored.id)
        return try await sender.sendGroupText(
            conversationID: conversationID,
            body: body,
            groups: groups,
            rosterConfirmed: refreshed != nil,
            messageID: messageID
        )
    }

    // MARK: - Update

    /// Applies `change` as one PATCH (see the type's invariants for the 409 retry), stores the result, rotates and
    /// redistributes the key after a removal, sends the key to added / approved members and writes the "You …" system
    /// rows. Returns the stored record.
    @discardableResult
    public func update(groupID: String, _ change: GroupChange) async throws(GroupFailure) -> GroupRecord {
        let own = try ownAci()
        guard var record = try storage({ try groups.group(id: groupID) }) else { throw .notFound }
        if !record.serverConfirmed, let fresh = try? await refresh(groupID: record.id) {
            // Never re-seal the state under a placeholder's unverified key.
            record = fresh
        }
        var retried = false
        while true {
            let plan = try Self.plan(change, on: record, newKey: makeKey)
            let response: GroupRevisionResponse
            do throws(MsgrAPIError) {
                response = try await client.patchGroup(id: record.id, plan.request)
            } catch {
                guard !retried, let conflict = GroupRevisionConflict(error) else { throw Self.failure(error) }
                retried = true
                if let fresh = try? await refresh(groupID: record.id) {
                    record = fresh
                }
                record.revision = conflict.revision
                continue
            }
            var next = plan.record
            next.revision = response.revision
            return try await commit(next, plan: plan, from: record, change: change, own: own)
        }
    }

    /// Leaves the group: removes this account from the roster (a pending joiner may only do this) and forgets every
    /// sender key of the group. No key is rotated; the remaining members forget their sender keys on their next
    /// `refresh`, so their next send redistributes a chain this account never receives.
    public func leave(groupID: String) async throws(GroupFailure) {
        let own = try ownAci()
        guard var record = try storage({ try groups.group(id: groupID) }) else { throw .notFound }
        let remaining = record.members.filter { $0.aci != own }
        let request = GroupPatchRequest(revision: record.revision, members: remaining.map(Self.wire))
        do throws(MsgrAPIError) {
            let response = try await client.patchGroup(id: record.id, request)
            record.revision = response.revision
        } catch {
            throw Self.failure(error)
        }
        record.members = remaining
        record.membership = .left
        record.senderKeyDistributed = false
        let left = record
        try storage {
            _ = try groups.save(left)
            if let key = left.key {
                try groups.rotateKey(groupID: left.id, key: key, revision: left.revision)
            }
        }
        try systemRow(record.id, GroupPresenterText.left)
    }

    // MARK: - Invite links

    /// Turns the invite link on (mints one; returns its id) or off. Minting replaces any earlier link on the server, so
    /// turning it off mints a replacement and discards its id: the old link stops working, but the replacement stays
    /// live on the server (only this device forgets it). The routes offer no revoke, so "off" is not revocation.
    @discardableResult
    public func setInviteLink(groupID: String, enabled: Bool) async throws(GroupFailure) -> String? {
        guard var record = try storage({ try groups.group(id: groupID) }) else { throw .notFound }
        let minted: InviteLinkResponse
        do throws(MsgrAPIError) {
            minted = try await client.mintInviteLink(groupID: record.id)
        } catch {
            throw Self.failure(error)
        }
        record.inviteLinkId = enabled ? minted.linkId.lowercased() : nil
        let saved = record
        try storage { _ = try groups.save(saved) }
        return saved.inviteLinkId
    }

    /// Joins through invite link `linkId`. A `pending` answer stores the group as pending (the screen shows "Waiting
    /// for an admin to approve"); the group key arrives as a `groupKey` document once an admin approves.
    ///
    /// A stored copy this account is not on the roster of is a placeholder seeded by an unverified 1:1 sender (any
    /// `groupKey` or group text for an unknown group creates one), so it is reset — no key, the joined revision, only
    /// this account on the roster, every sender key forgotten — and the server's roster is fetched (best effort), so
    /// the real admin's `groupKey` is the one that applies.
    ///
    /// MSGR-31.12-IOS: a 410 is `.inviteExpired` (the link was reset or turned off), so a preview can say so; nothing
    /// is stored for it.
    public func join(linkId: String) async throws(GroupFailure) -> GroupJoinOutcome {
        let own = try ownAci()
        let joined: JoinGroupResponse
        do throws(MsgrAPIError) {
            joined = try await client.joinGroup(linkId: linkId.lowercased())
        } catch {
            if case .http(status: 410, body: _) = error {
                throw .inviteExpired
            }
            throw Self.failure(error)
        }
        let pending = joined.role == GroupRole.pending.rawValue
        let stored = try storage { try groups.group(id: joined.id) }
        let conversationID: String
        if var record = stored, record.role(of: own) != nil {
            record.revision = max(record.revision, joined.revision)
            record.membership = pending ? .pending : .member
            let saved = record
            conversationID = try storage { try groups.save(saved) }
        } else {
            let reset = GroupRecord(
                id: joined.id,
                key: nil,
                revision: joined.revision,
                name: nil,
                membership: pending ? .pending : .member,
                members: [GroupMember(aci: own, role: pending ? .pending : .member)],
                serverConfirmed: false
            )
            conversationID = try storage { try groups.resetPlaceholder(reset) }
        }
        _ = try? await refresh(groupID: joined.id)
        return GroupJoinOutcome(groupID: joined.id.lowercased(), conversationID: conversationID, isPending: pending)
    }
}
