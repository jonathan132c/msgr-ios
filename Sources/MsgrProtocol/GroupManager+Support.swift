import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Moved here unchanged (but for the MSGR-33.15-IOS 404 wipe) from GroupManager.swift for the actor's body length.
public extension GroupManager {
    /// Turns the invite link on (mints one; returns its id) or off. Minting replaces any earlier link on the server, so
    /// turning it off mints a replacement and discards its id: the old link stops working, but the replacement stays
    /// live on the server (only this device forgets it). The routes offer no revoke, so "off" is not revocation.
    @discardableResult
    func setInviteLink(groupID: String, enabled: Bool) async throws(GroupFailure) -> String? {
        guard var record = try storage({ try groups.group(id: groupID) }) else { throw .notFound }
        let minted: InviteLinkResponse
        do throws(MsgrAPIError) {
            minted = try await client.mintInviteLink(groupID: record.id)
        } catch {
            throw await routeFailure(error, groupID: record.id)
        }
        record.inviteLinkId = enabled ? minted.linkId.lowercased() : nil
        let saved = record
        try storage { _ = try groups.save(saved) }
        return saved.inviteLinkId
    }
}

/// `GroupManager`'s planning, commit and wire helpers (MSGR-6.3-IOS), kept beside GroupManager.swift only to keep that
/// file within the length limits.
extension GroupManager {
    // MARK: - Planning

    /// One planned PATCH: the record as it will be once accepted, the request, and the new key when it rotates.
    struct Plan {
        let record: GroupRecord
        let request: GroupPatchRequest
        let newKey: Data?
    }

    /// Plans `change` against `record` (its revision is the one the PATCH carries). The state is re-sealed whenever it
    /// changed or the key rotates; a rotation is planned when an active (non-pending) member is removed.
    static func plan(
        _ change: GroupChange,
        on record: GroupRecord,
        newKey makeKey: () -> Data
    ) throws(GroupFailure) -> Plan {
        var next = record
        next.name = change.name ?? record.name
        next.description = change.description ?? record.description
        next.timerSeconds = change.timerSeconds.map(DisappearingTimer.normalized) ?? record.timerSeconds
        next.permissions = change.permissions ?? record.permissions
        next.inviteLinkApproval = change.inviteLinkApproval ?? record.inviteLinkApproval
        next.blockScreenshotters = change.blockScreenshotters ?? record.blockScreenshotters
        let removed = Set(change.removeMembers)
        let approved = Set(change.approveMembers)
        next.members = record.members.filter { !removed.contains($0.aci) }.map { member in
            var member = member
            if approved.contains(member.aci), member.role == .pending {
                member.role = .member
            }
            return member
        }
        for aci in unique(change.addMembers) where next.role(of: aci) == nil {
            next.members.append(GroupMember(aci: aci, role: .member))
        }
        let rotates = record.members.contains { removed.contains($0.aci) && $0.role != .pending }
        let newKey = rotates ? makeKey() : nil
        let stateChanged = next.name != record.name || next.description != record.description
            || next.timerSeconds != record.timerSeconds
        var sealed: Data?
        if stateChanged || rotates {
            guard let key = newKey ?? record.key else { throw .invalidState }
            sealed = try GroupStateCipher.seal(
                GroupState(
                    name: next.name ?? "",
                    description: next.description,
                    avatarAttachmentId: next.avatarAttachmentId,
                    timerSeconds: next.timerSeconds
                ),
                key: key
            )
        }
        if let newKey {
            next.key = newKey
            next.senderKeyDistributed = false
        }
        let rosterChanged = next.members != record.members
        let request = GroupPatchRequest(
            revision: record.revision,
            members: rosterChanged ? next.members.map(wire) : nil,
            permissions: change.permissions.map(wire),
            stateCiphertext: sealed,
            inviteLinkApproval: change.inviteLinkApproval,
            blockScreenshotters: change.blockScreenshotters
        )
        return Plan(record: next, request: request, newKey: newKey)
    }

    // MARK: - Commit

    /// Stores an accepted PATCH, rotates the key when the plan did, distributes the key and writes the system rows.
    func commit(
        _ next: GroupRecord,
        plan: Plan,
        from previous: GroupRecord,
        change: GroupChange,
        own: String
    ) async throws(GroupFailure) -> GroupRecord {
        let gained = next.members.filter { member in
            member.role != .pending && previous.role(of: member.aci).map { $0 == .pending } ?? true
        }.map(\.aci)
        var stored = next
        if !gained.isEmpty {
            // New members need this device's sender key too: the next send redistributes to everyone.
            stored.senderKeyDistributed = false
        }
        let final = stored
        try storage {
            _ = try groups.save(final)
            if let newKey = plan.newKey {
                try groups.rotateKey(groupID: final.id, key: newKey, revision: final.revision)
            }
        }
        try writeSystemRows(for: change, previous: previous, next: final, gained: gained)
        // MSGR-33.17-IOS AC3(b): the relay's GET names no actor, so this account's other devices learn that IT made the
        // change from a group `sentSync` of a `screenshotPolicy` (best effort, like every own-device copy).
        // MSGR-11.263-IOS: its stamp is taken here, but it is SENT after the key distribution, so the best-effort
        // `GET /devices` lookup never delays the key a new member needs; a distribution failure is thrown after it.
        let syncStamp = Int64(clamping: clock.nowMilliseconds)
        var distributionFailure: GroupFailure?
        do throws(GroupFailure) {
            if plan.newKey != nil {
                try await distributeKey(final, to: final.recipients(excluding: own))
            } else if !gained.isEmpty {
                try await distributeKey(final, to: gained.filter { $0 != own })
            }
        } catch {
            distributionFailure = error
        }
        if final.blockScreenshotters != previous.blockScreenshotters {
            await sender.syncGroupSent(
                .screenshotPolicy(blockScreenshotters: final.blockScreenshotters, timestamp: syncStamp),
                groupID: final.id,
                timestamp: syncStamp
            )
        }
        if let distributionFailure {
            throw distributionFailure
        }
        return final
    }

    func writeSystemRows(
        for change: GroupChange,
        previous: GroupRecord,
        next: GroupRecord,
        gained: [String]
    ) throws(GroupFailure) {
        if next.name != previous.name {
            try systemRow(next.id, GroupPresenterText.renamed)
        }
        if next.timerSeconds != previous.timerSeconds {
            try systemRow(next.id, DisappearingTimer.localChangeText(seconds: next.timerSeconds))
        }
        if next.blockScreenshotters != previous.blockScreenshotters {
            // MSGR-33.17-IOS: the admin who made the change sees "You required …"; commit() saved the flag first, so
            // the next refresh finds no difference and writes no group-form row.
            try systemRow(next.id, ScreenshotRequirementText.localChange(required: next.blockScreenshotters))
        }
        var added: [String?] = []
        for aci in gained {
            let name = try storage { try groups.memberName(groupID: next.id, aci: aci) }
            if previous.role(of: aci) == .pending {
                try systemRow(next.id, GroupPresenterText.member(.approved, name: name))
            } else {
                added.append(name)
            }
        }
        if !added.isEmpty {
            // MSGR-6.5-IOS: one "You added Mara and Jonas" row for the whole add, as the design shows it.
            try systemRow(next.id, GroupPresenterText.added(names: added))
        }
        for aci in change.removeMembers where previous.role(of: aci).map({ $0 != .pending }) ?? false {
            let name = try storage { try groups.memberName(groupID: next.id, aci: aci) }
            try systemRow(next.id, GroupPresenterText.member(.removed, name: name))
        }
    }

    // MARK: - Helpers

    /// Sends `record`'s key at its revision to `acis` (1:1, LibSignalClient, concurrent and bounded). A member it
    /// cannot reach stays recorded as owed the key (`group_key_pending`) and is re-sent it before the next group send,
    /// so a failure after the PATCH committed never strands the rest of the roster without the key.
    func distributeKey(_ record: GroupRecord, to acis: [String]) async throws(GroupFailure) {
        guard let key = record.key, !acis.isEmpty else { return }
        do throws(MessageSendFailure) {
            try await sender.sendGroupKey(
                groupID: record.id,
                key: key,
                revision: record.revision,
                to: acis,
                groups: groups
            )
        } catch {
            throw .distributionFailed(error)
        }
    }

    func systemRow(_ groupID: String, _ text: String) throws(GroupFailure) {
        let timestamp = Int64(clamping: clock.nowMilliseconds)
        try storage { _ = try groups.insertSystemRow(groupID: groupID, text: text, timestamp: timestamp) }
    }

    func ownAci() throws(GroupFailure) -> String {
        guard let credential = client.credential else { throw .missingCredential }
        return credential.aci.lowercased()
    }

    func storage<T>(_ body: () throws -> T) throws(GroupFailure) -> T {
        do {
            return try body()
        } catch {
            throw .storage
        }
    }

    /// The members of `previous` that were active (not pending), are not this account and are absent from `current`:
    /// whoever holds this group's sender keys but is no longer on the server's roster.
    static func departed(from previous: [GroupMember], to current: [GroupMember], own: String) -> [String] {
        let remaining = Set(current.map(\.aci))
        return previous.filter { $0.role != .pending && $0.aci != own && !remaining.contains($0.aci) }.map(\.aci)
    }

    static func unique(_ acis: [String]) -> [String] {
        var seen = Set<String>()
        return acis.filter { seen.insert($0).inserted }
    }

    static func wire(_ permissions: GroupPermissions) -> GroupPermissionsWire {
        GroupPermissionsWire(
            addMembers: permissions.addMembers.rawValue,
            sendMessages: permissions.sendMessages.rawValue,
            editInfo: permissions.editInfo.rawValue,
            pinMessages: permissions.pinMessages.rawValue
        )
    }

    static func wire(_ member: GroupMember) -> GroupMemberWire {
        GroupMemberWire(aci: member.aci, role: member.role.rawValue)
    }

    static func permissions(_ wire: GroupPermissionsWire) -> GroupPermissions? {
        guard let add = GroupAccess(rawValue: wire.addMembers),
              let send = GroupAccess(rawValue: wire.sendMessages),
              let edit = GroupAccess(rawValue: wire.editInfo),
              let pin = GroupAccess(rawValue: wire.pinMessages)
        else { return nil }
        return GroupPermissions(addMembers: add, sendMessages: send, editInfo: edit, pinMessages: pin)
    }

    /// MSGR-33.15-IOS: the payload-free failure for a route error on `groupID`, after `wiper` wiped the group when the
    /// route answered 404 and this device held it (never on a 403, a 5xx or a network error).
    func routeFailure(_ error: MsgrAPIError, groupID: String) async -> GroupFailure {
        if let wiper {
            await wiper.routeFailed(error, groupID: groupID)
        }
        return Self.failure(error)
    }

    /// The payload-free failure for a route error.
    static func failure(_ error: MsgrAPIError) -> GroupFailure {
        switch error {
        case .missingCredential: .missingCredential
        case .http(status: 403, body: _): .forbidden
        case .http(status: 404, body: _): .notFound
        case .http(status: 409, body: _) where error.serverErrorCode == "GROUP_FULL": .groupFull
        case .http(status: 409, body: _) where GroupRevisionConflict(error) != nil: .revisionConflict
        default: .network
        }
    }
}
