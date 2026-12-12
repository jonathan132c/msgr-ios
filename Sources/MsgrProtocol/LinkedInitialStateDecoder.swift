import Foundation
import MsgrCore
import MsgrStorage

private typealias Walk = LinkedInitialStateDecoder

/// The CONSUMER's strict reader of the `msgr-linked-initial-state-v1` document (MSGR-32.13-IOS,
/// contracts/schemas/linked-initial-state-v1.json, docs/linked-initial-state.md). It is written against the published
/// schema, never against the producer's encoder, so a producer that drifts is refused rather than half-imported.
///
/// Invariants:
/// - The schema is CLOSED: an unknown key at any level, a missing required key, a `null`, a wrong type, an
///   out-of-enum value or `v != 1` refuses the whole document; nothing is partially mapped.
/// - The document is parsed ONCE (MSGR-11.255-IOS): the snapshot can be tens of MiB, so the closed-key walk runs inside
///   the typed `JSONDecoder` pass rather than in a second, untyped parse of the same bytes.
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

    /// The import `bytes` describe, or `.malformed`. The bytes are parsed once, by `JSONDecoder` (MSGR-11.255-IOS).
    static func decode(_ bytes: Data) throws(Refusal) -> LinkedStateImportData {
        let snapshot: LinkedStateSnapshot
        do {
            snapshot = try JSONDecoder().decode(ClosedDocument.self, from: bytes).snapshot.validated()
        } catch {
            throw .malformed
        }
        return try map(snapshot)
    }

    // MARK: - Closed key sets

    /// A string coding key, so a container can be asked for the keys it holds whatever they are.
    private struct Key: CodingKey {
        let stringValue: String
        let intValue: Int? = nil

        init(_ stringValue: String) {
            self.stringValue = stringValue
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    /// The typed parse of the document with the closed-schema walk inside it. A `Decodable` ignores unknown keys and
    /// reads a `null` optional as absent, so the walk looks at every object's raw keys and nulls through the SAME
    /// decoder the snapshot is then read from: one parse of the bytes, not a second one beside the typed decode.
    private struct ClosedDocument: Decodable {
        let snapshot: LinkedStateSnapshot

        init(from decoder: any Decoder) throws {
            let root = try decoder.container(keyedBy: Key.self)
            try Walk.check(root, as: "root")
            try Walk.checkAll(in: root, "contacts", as: "contact")
            try Walk.checkAll(in: root, "conversations", as: "conversation")
            try Walk.checkAll(in: root, "groups", as: "group") { group in
                let permissions = try group.nestedContainer(keyedBy: Key.self, forKey: Key("permissions"))
                try Walk.check(permissions, as: "permissions")
                try Walk.checkAll(in: group, "members", as: "member")
            }
            let settings = try root.nestedContainer(keyedBy: Key.self, forKey: Key("settings"))
            try Walk.check(settings, as: "settings")
            snapshot = try LinkedStateSnapshot(from: decoder)
        }
    }

    /// Whether an object holding `keys` is exactly `shape`'s (all required, nothing else) and holds no `null`.
    private static func closed(_ keys: Set<String>, hasNull: Bool, as name: String) -> Bool {
        guard let shape = shapes[name] else { return false }
        return shape.required.isSubset(of: keys) && keys.isSubset(of: shape.required.union(shape.optional))
            && !hasNull
    }

    private static func check(_ object: KeyedDecodingContainer<Key>, as name: String) throws {
        let keys = Set(object.allKeys.map(\.stringValue))
        let hasNull = try object.allKeys.contains { try object.decodeNil(forKey: $0) }
        guard closed(keys, hasNull: hasNull, as: name) else { throw Refusal.malformed }
    }

    /// Checks every object of the array under `key`, then hands each to `children` (its nested objects).
    private static func checkAll(
        in parent: KeyedDecodingContainer<Key>,
        _ key: String,
        as name: String,
        children: (KeyedDecodingContainer<Key>) throws -> Void = { _ in }
    ) throws {
        var list = try parent.nestedUnkeyedContainer(forKey: Key(key))
        while !list.isAtEnd {
            let object = try list.nestedContainer(keyedBy: Key.self)
            try check(object, as: name)
            try children(object)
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
