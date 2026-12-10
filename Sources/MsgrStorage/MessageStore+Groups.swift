import Foundation
import GRDB
import MsgrCore

/// Groups (MSGR-6.3-IOS) inside `MessageStore.apply`'s one transaction: group texts, group attachments
/// (MSGR-6.12-IOS) and incoming group keys.
extension MessageStore {
    /// SQL columns for an incoming group text's sender-name SOURCES (the conversation screen's bubble label,
    /// MSGR-6.10-IOS): `group_sender` (1 on an incoming group text, else 0), the sender's peer_profiles fields
    /// (through `groupSenderProfileJoinSQL`) and `sender_fallback_name` (the direct conversation's title, else the
    /// roster's display name). `groupSenderName(_:)` resolves them exactly as `GroupStore.memberName` does — the chain
    /// is never spelled in SQL (`DisplayNameRule`). Read at snapshot time, so the live observation tracks
    /// peer_profiles and a name learned later renames the bubble. Never an aci.
    static let groupSenderNameSQL = """
    CASE WHEN c.kind = 'group' AND m.direction = 'incoming' AND m.kind = 'text' THEN 1 ELSE 0 END AS group_sender,
        sp.nickname AS sender_nickname, sp.name AS sender_profile_name, sp.username AS sender_username,
        sp.contact_name AS sender_contact_name,
        CASE WHEN c.kind = 'group' AND m.direction = 'incoming' AND m.kind = 'text' THEN COALESCE(
            (SELECT NULLIF(TRIM(d.title), '') FROM conversations d
             WHERE d.kind = 'direct' AND d.recipient_aci = m.sender_aci),
            (SELECT NULLIF(TRIM(gm.display_name), '') FROM group_members gm JOIN groups g ON g.id = gm.group_id
             WHERE g.conversation_id = c.id AND gm.aci = m.sender_aci)
        ) END AS sender_fallback_name
    """

    /// The join `groupSenderNameSQL`'s `sp` columns read: the sender's peer_profiles row (keyed by the lowercased
    /// aci, at most one), only for an incoming group text.
    static let groupSenderProfileJoinSQL = """
    LEFT JOIN peer_profiles sp ON c.kind = 'group' AND m.direction = 'incoming' AND m.kind = 'text'
        AND sp.aci = LOWER(m.sender_aci)
    """

    /// A snapshot row's group sender name: `DisplayNameRule` over the sender's peer_profiles fields, else the direct
    /// title / roster name, else "Unknown" — the order of `GroupStore.memberName`, so a bubble and Group info always
    /// agree. nil outside an incoming group text.
    static func groupSenderName(_ row: Row) -> String? {
        let isGroupSender: Bool = row["group_sender"]
        guard isGroupSender else { return nil }
        let fallback: String? = row["sender_fallback_name"]
        return DisplayNameRule.resolve(
            nickname: row["sender_nickname"],
            profileName: row["sender_profile_name"],
            username: row["sender_username"],
            deviceContactName: row["sender_contact_name"]
        ) ?? fallback ?? "Unknown"
    }

    /// `apply`'s group kinds (a group text, a group key, a processed sender key); `.ignored` for any other content.
    /// MSGR-33.15-IOS: any of them naming a wiped group writes nothing (`.droppedForWipedGroup`, only the guid), so
    /// no placeholder recreates a group this device wiped.
    static func applyGroupContent(
        _ content: IncomingContent,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        if let named = groupNamed(by: content), try isGroupWiped(db, groupID: named) {
            return .droppedForWipedGroup
        }
        return switch content {
        case let .groupText(groupID, timestamp, body, quote, timer):
            try applyGroupText(
                groupID: groupID,
                IncomingText(
                    timestamp: timestamp,
                    body: body,
                    quote: quote,
                    profileKey: nil,
                    expireTimerSeconds: timer
                ),
                from: source,
                db: db
            )
        case let .groupAttachment(groupID, documentGroupID, timestamp, body, attachments, timer):
            try applyGroupAttachment(
                groupID: groupID,
                documentGroupID: documentGroupID,
                IncomingAttachment(
                    timestamp: timestamp, body: body, attachments: attachments, expireTimerSeconds: timer
                ),
                from: source,
                db: db
            )
        case let .groupKey(groupID, key, revision):
            try applyGroupKey(groupID: groupID, key: key, revision: revision, from: source, db: db)
        case let .senderKeyDistribution(groupID):
            .senderKeyRecorded(groupID: groupID.lowercased())
        default:
            .ignored
        }
    }

    /// The group a group kind names (nil for any other content).
    private static func groupNamed(by content: IncomingContent) -> String? {
        switch content {
        case let .groupText(groupID, _, _, _, _), let .groupAttachment(groupID, _, _, _, _, _),
             let .groupKey(groupID, _, _), let .senderKeyDistribution(groupID):
            groupID
        default:
            nil
        }
    }

    /// Stores a group text in the group's conversation (created untitled, with the sender on its roster, when this
    /// device does not know the group yet), bumps the unread count and clears the typing state. A known group takes
    /// texts only from its active roster (`admin` / `member`): anyone else — a stranger, a pending joiner, a removed
    /// member — is ignored (only the guid is recorded), so nothing is attributed to a group its sender is not in.
    static func applyGroupText(
        groupID: String,
        _ text: IncomingText,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard try admitsGroupSender(db, groupID: groupID, aci: source.aci) else { return .ignored }
        let conversationID = try groupConversation(db, groupID: groupID, creatingWith: source.aci)
        let id = UUID().uuidString.lowercased()
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: text.timestamp,
                body: text.body,
                senderAci: source.aci,
                direction: .incoming,
                guid: source.guid,
                quoteTimestamp: text.quote?.timestamp,
                quoteAuthorAci: text.quote?.authorAci?.lowercased(),
                quoteText: text.quote?.text,
                expireTimerSeconds: DisappearingTimer.isOn(text.expireTimerSeconds)
                    ? DisappearingTimer.normalized(text.expireTimerSeconds) : nil,
                expiresAt: nil
            ),
            senderDeviceId: source.deviceId
        )
        try db.execute(
            sql: "UPDATE conversations SET unread_count = unread_count + 1 WHERE id = ?",
            arguments: [conversationID]
        )
        return .storedText(messageID: id, conversationID: conversationID)
    }

    /// MSGR-6.12-IOS: stores a group attachment message in the group's conversation exactly where `applyGroupText`
    /// would store a text from the same sender (same roster rule, same placeholder for an unknown group), its files
    /// `pending` with their transport keys like a 1:1 attachment's, so the caller downloads them after the ack. The
    /// document must name the group whose sender key decrypted it (the envelope's tag, which `decryptGroup` already
    /// matched against the sender-key message's distribution id): one naming another group — or none — is ignored
    /// (only the guid is recorded), re-derived here rather than trusted from the caller.
    static func applyGroupAttachment(
        groupID: String,
        documentGroupID: String?,
        _ message: IncomingAttachment,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        guard let documentGroupID, documentGroupID.lowercased() == groupID.lowercased(),
              try admitsGroupSender(db, groupID: groupID, aci: source.aci)
        else { return .ignored }
        let expiry = message.expiry(receivedAt: source.receivedAt)
        if let expiry, expiry <= source.receivedAt {
            return .ignored
        }
        let conversationID = try groupConversation(db, groupID: groupID, creatingWith: source.aci)
        let id = UUID().uuidString.lowercased()
        try insert(
            db,
            NewMessage(
                id: id,
                conversationID: conversationID,
                timestamp: message.timestamp,
                body: message.body,
                senderAci: source.aci,
                direction: .incoming,
                guid: source.guid,
                expireTimerSeconds: DisappearingTimer.isOn(message.expireTimerSeconds)
                    ? DisappearingTimer.normalized(message.expireTimerSeconds) : nil,
                expiresAt: expiry
            ),
            senderDeviceId: source.deviceId,
            alwaysExcludeFromBackup: expiry != nil
        )
        try insertAttachments(db, messageID: id, message.attachments)
        try db.execute(
            sql: "UPDATE conversations SET unread_count = unread_count + 1 WHERE id = ?",
            arguments: [conversationID]
        )
        return .storedAttachment(messageID: id, conversationID: conversationID)
    }

    /// Whether `aci` may add to `groupID`'s transcript: a known group admits only its active roster (`admin` /
    /// `member`) — a stranger, a pending joiner or a removed member is not — and an unknown group admits the sender
    /// (it becomes an untitled placeholder holding them, `groupConversation`).
    private static func admitsGroupSender(_ db: Database, groupID: String, aci: String) throws -> Bool {
        guard try GroupStore.conversationID(db, groupID: groupID) != nil else { return true }
        let role = try String.fetchOne(
            db,
            sql: "SELECT role FROM group_members WHERE group_id = ? AND aci = ?",
            arguments: [groupID.lowercased(), aci]
        )
        return role == GroupRole.admin.rawValue || role == GroupRole.member.rawValue
    }

    /// Stores a member's `groupKey`. A key that is not 32 bytes is ignored (only the guid is recorded). An unknown
    /// group becomes an unconfirmed placeholder holding the key. An unconfirmed placeholder takes the next key from
    /// ANY sender at any revision (its roster and revision are only what an unverified 1:1 sender chose, so they cannot
    /// gate the real admin's key; `GroupManager.refresh` keeps a key only when the server's state opens under it). A
    /// confirmed group ignores a sender that is not an active member and a revision older than the stored one. A
    /// different key from an admin rotates the stored one: every sender key of the group is forgotten and the next send
    /// redistributes.
    static func applyGroupKey(
        groupID: String,
        key: Data,
        revision: Int,
        from source: EnvelopeSource,
        db: Database
    ) throws -> IncomingApplyOutcome {
        let id = groupID.lowercased()
        guard key.count == 32, UUID(uuidString: id) != nil else { return .ignored }
        guard let stored = try Row.fetchOne(
            db,
            sql: "SELECT group_key, revision, server_confirmed FROM groups WHERE id = ?",
            arguments: [id]
        ) else {
            _ = try GroupStore.save(
                GroupRecord(
                    id: id,
                    key: key,
                    revision: revision,
                    name: nil,
                    members: [GroupMember(aci: source.aci, role: .member)],
                    serverConfirmed: false
                ),
                db: db
            )
            return .groupKeyApplied(groupID: id)
        }
        let storedKey: Data? = stored["group_key"]
        var acceptedRevision = revision
        let confirmed: Bool = stored["server_confirmed"]
        if confirmed {
            let role = try String.fetchOne(
                db,
                sql: "SELECT role FROM group_members WHERE group_id = ? AND aci = ?",
                arguments: [id, source.aci]
            )
            let storedRevision: Int = stored["revision"]
            let active = role == GroupRole.admin.rawValue || role == GroupRole.member.rawValue
            guard active, revision >= storedRevision else { return .ignored }
            if role != GroupRole.admin.rawValue {
                // A member may forward the current key or supply the first key, but only an admin rotates it.
                guard storedKey == nil || storedKey == key else { return .ignored }
                // The member's claimed revision must not fence out a subsequent legitimate admin rotation.
                acceptedRevision = storedRevision
            }
        }
        if storedKey == key {
            try db.execute(sql: "UPDATE groups SET revision = ? WHERE id = ?", arguments: [acceptedRevision, id])
        } else {
            try db.execute(
                sql: "UPDATE groups SET group_key = ?, revision = ?, sender_key_distributed = 0 WHERE id = ?",
                arguments: [key, acceptedRevision, id]
            )
            if storedKey != nil || !confirmed {
                try GroupStore.clearSenderKeys(db, groupID: id)
            }
        }
        return .groupKeyApplied(groupID: id)
    }

    /// The conversation of `groupID`, creating an untitled, unconfirmed placeholder group (no key yet, `sender` on its
    /// roster) when none exists.
    private static func groupConversation(
        _ db: Database,
        groupID: String,
        creatingWith sender: String
    ) throws -> String {
        if let existing = try GroupStore.conversationID(db, groupID: groupID) {
            return existing
        }
        return try GroupStore.save(
            GroupRecord(
                id: groupID,
                key: nil,
                revision: 0,
                name: nil,
                members: [GroupMember(aci: sender, role: .member)],
                serverConfirmed: false
            ),
            db: db
        )
    }
}
