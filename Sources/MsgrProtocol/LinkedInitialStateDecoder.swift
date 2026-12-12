import Foundation
import MsgrCore
import MsgrStorage

/// The CONSUMER's strict reader of the `msgr-linked-initial-state-v1` document (MSGR-32.13-IOS,
/// contracts/schemas/linked-initial-state-v1.json, docs/linked-initial-state.md). It is written against the published
/// schema, never against the producer's encoder, so a producer that drifts is refused rather than half-imported.
///
/// Invariants:
/// - The schema is CLOSED: an unknown key at any level, a missing required key, a `null`, a wrong type, an
///   out-of-enum value or `v != 1` refuses the whole document; nothing is partially mapped.
/// - Identifiers and keys are re-derived, not trusted: acis and group ids are lowercase UUIDs, profile and group keys
///   are exactly 32 bytes, timers are not negative, a conversation's `recipientAci` / `groupId` agree with its kind
///   and a group conversation names a group the document carries; merge keys are unique.
/// - `Refusal` is payload-free: no case carries a key, an aci, a name or a byte of the document. Nothing logs.
enum LinkedInitialStateDecoder {
    /// Why a document was not accepted.
    enum Refusal: Error, Equatable, Sendable {
        case malformed
    }

    /// One object's key sets, copied from the schema's `required` / `properties`.
    struct Shape: Equatable {
        let required: Set<String>
        let optional: Set<String>
    }

    /// The closed key sets, by schema definition (`root` is the document itself). Tests pin them equal to the schema.
    static let shapes: [String: Shape] = [
        "root": Shape(required: ["v", "contacts", "groups", "conversations", "settings"], optional: []),
        "contact": Shape(required: ["aci", "numberHashes"], optional: ["profileKey", "username"]),
        "permissions": Shape(required: ["addMembers", "editInfo", "pinMessages", "sendMessages"], optional: []),
        "member": Shape(required: ["aci", "role"], optional: []),
        "group": Shape(
            required: [
                "groupId", "key", "revision", "description", "timerSeconds", "permissions", "inviteLinkApproval",
                "members",
            ],
            optional: ["name", "inviteLinkId"]
        ),
        "conversation": Shape(
            required: ["id", "kind", "timerSeconds", "pinned", "blocked", "requestState"],
            optional: ["recipientAci", "groupId", "title"]
        ),
        "settings": Shape(
            required: [
                "readReceipts", "typingIndicators", "linkPreviews", "defaultTimerSeconds", "numberVisibility",
                "findByNumber",
            ],
            optional: ["username"]
        ),
    ]

    /// The import `bytes` describe, or `.malformed`.
    static func decode(_ bytes: Data) throws(Refusal) -> LinkedStateImportData {
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              closed(root, as: "root"),
              closedChildren(of: root),
              let snapshot = try? LinkedStateSnapshot.decode(bytes)
        else { throw .malformed }
        return try map(snapshot)
    }

    // MARK: - Closed key sets

    /// Whether `object` holds exactly `shape`'s keys (all required, nothing else) and no `null`.
    private static func closed(_ object: [String: Any], as name: String) -> Bool {
        guard let shape = shapes[name] else { return false }
        let keys = Set(object.keys)
        return shape.required.isSubset(of: keys) && keys.isSubset(of: shape.required.union(shape.optional))
            && !object.values.contains { $0 is NSNull }
    }

    private static func all(_ value: Any?, as name: String) -> Bool {
        guard let list = value as? [[String: Any]] else { return false }
        return list.allSatisfy { closed($0, as: name) }
    }

    private static func closedChildren(of root: [String: Any]) -> Bool {
        guard all(root["contacts"], as: "contact"), all(root["conversations"], as: "conversation"),
              let groups = root["groups"] as? [[String: Any]],
              let settings = root["settings"] as? [String: Any], closed(settings, as: "settings")
        else { return false }
        return groups.allSatisfy { group in
            guard closed(group, as: "group"), let permissions = group["permissions"] as? [String: Any] else {
                return false
            }
            return closed(permissions, as: "permissions") && all(group["members"], as: "member")
        }
    }

    // MARK: - Values

    private static func isAci(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }

    private static func map(_ snapshot: LinkedStateSnapshot) throws(Refusal) -> LinkedStateImportData {
        var groups: [GroupRecord] = []
        for source in snapshot.groups {
            try groups.append(group(source))
        }
        let groupIds = Set(groups.map(\.id))
        var contacts: [LinkedStateImportData.Contact] = []
        for source in snapshot.contacts {
            try contacts.append(contact(source))
        }
        var conversations: [LinkedStateImportData.Conversation] = []
        for source in snapshot.conversations {
            try conversations.append(conversation(source, groupIds: groupIds))
        }
        guard conversations.filter({ $0.kind == .noteToSelf }).count <= 1,
              Set(conversations.compactMap(\.groupId)).count == conversations.compactMap(\.groupId).count
        else { throw .malformed }
        return try LinkedStateImportData(
            contacts: contacts,
            groups: groups,
            conversations: conversations,
            settings: settings(snapshot.settings)
        )
    }

    private static func contact(
        _ source: LinkedStateSnapshot.Contact
    ) throws(Refusal) -> LinkedStateImportData.Contact {
        guard isAci(source.aci), source.profileKey.map({ $0.count == 32 }) ?? true else { throw .malformed }
        if let username = source.username {
            guard Username(username)?.value == username else { throw .malformed }
        }
        return LinkedStateImportData.Contact(
            aci: source.aci,
            numberHashes: source.numberHashes,
            profileKey: source.profileKey,
            username: source.username
        )
    }

    private static func group(_ source: LinkedStateSnapshot.Group) throws(Refusal) -> GroupRecord {
        guard isAci(source.groupId), source.key.count == 32, source.revision >= 0, source.timerSeconds >= 0,
              let addMembers = GroupAccess(rawValue: source.permissions.addMembers),
              let editInfo = GroupAccess(rawValue: source.permissions.editInfo),
              let pinMessages = GroupAccess(rawValue: source.permissions.pinMessages),
              let sendMessages = GroupAccess(rawValue: source.permissions.sendMessages),
              Set(source.members.map(\.aci)).count == source.members.count
        else { throw .malformed }
        var members: [GroupMember] = []
        for member in source.members {
            guard isAci(member.aci), let role = GroupRole(rawValue: member.role) else { throw .malformed }
            members.append(GroupMember(aci: member.aci, role: role))
        }
        return GroupRecord(
            id: source.groupId,
            key: source.key,
            revision: source.revision,
            name: source.name,
            description: source.description,
            timerSeconds: source.timerSeconds,
            permissions: GroupPermissions(
                addMembers: addMembers,
                sendMessages: sendMessages,
                editInfo: editInfo,
                pinMessages: pinMessages
            ),
            inviteLinkId: source.inviteLinkId,
            inviteLinkApproval: source.inviteLinkApproval,
            membership: .member,
            members: members,
            senderKeyDistributed: false,
            serverConfirmed: true
        )
    }

    private static func conversation(
        _ source: LinkedStateSnapshot.Conversation,
        groupIds: Set<String>
    ) throws(Refusal) -> LinkedStateImportData.Conversation {
        guard !source.id.isEmpty, source.timerSeconds >= 0,
              let kind = ConversationKind(rawValue: source.kind),
              let state = ConversationRequestState(rawValue: source.requestState)
        else { throw .malformed }
        switch kind {
        case .direct:
            guard let aci = source.recipientAci, isAci(aci), source.groupId == nil else { throw .malformed }
        case .group:
            guard source.recipientAci == nil, let groupId = source.groupId, groupIds.contains(groupId) else {
                throw .malformed
            }
        case .noteToSelf:
            guard source.recipientAci == nil, source.groupId == nil else { throw .malformed }
        }
        return LinkedStateImportData.Conversation(
            id: source.id,
            kind: kind,
            recipientAci: source.recipientAci,
            groupId: source.groupId,
            title: source.title,
            timerSeconds: source.timerSeconds,
            pinned: source.pinned,
            blocked: source.blocked,
            requestState: state
        )
    }

    private static func settings(
        _ source: LinkedStateSnapshot.Settings
    ) throws(Refusal) -> LinkedStateImportData.Settings {
        guard source.defaultTimerSeconds >= 0,
              let visibility = NumberVisibility(rawValue: source.numberVisibility),
              let findByNumber = FindByNumber(rawValue: source.findByNumber)
        else { throw .malformed }
        if let username = source.username {
            guard Username(username)?.value == username else { throw .malformed }
        }
        return LinkedStateImportData.Settings(
            readReceipts: source.readReceipts,
            typingIndicators: source.typingIndicators,
            linkPreviews: source.linkPreviews,
            defaultTimerSeconds: source.defaultTimerSeconds,
            numberVisibility: visibility,
            findByNumber: findByNumber,
            username: source.username
        )
    }
}
